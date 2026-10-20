package dev.bridgey.android

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

// PERSISTENT DIAGNOSTICS V1 (Android)
//
// Append-only JSONL files in the app's private storage (files/diagnostics), written by one
// background thread from a bounded queue: a caller never waits for the disk, a full queue drops
// the line (counted), and a write error is counted and never thrown. Two rotating channels:
// `events` (every diagnostic event) and `incidents` (connectivity, session, network, power and
// lifecycle events only), so an incident's summary outlives the busier full timeline.
// Every line is self-contained: a line torn by a crash is skipped on read and never hides older ones.

internal data class DiagnosticLogConfig(
    /** Rotate the current file once it would exceed this size. */
    val eventFileBytes: Long = 200_000,
    /** Files kept per channel, the current one included (the oldest is deleted on rotation). */
    val eventFiles: Int = 4,
    val incidentFileBytes: Long = 100_000,
    val incidentFiles: Int = 2,
    /** Lines waiting for the writer; more are dropped (counted), never queued without bound. */
    val queueLimit: Int = 1_000,
) {
    val totalBytes: Long get() = eventFileBytes * eventFiles + incidentFileBytes * incidentFiles
}

/** One channel's files: `<base>.jsonl` (current) and `<base>.1.jsonl` .. (older). Writer thread only. */
internal class JsonlRing(private val directory: File, private val base: String, private val fileBytes: Long, private val files: Int) {
    private var out: FileOutputStream? = null
    private var size = 0L
    var rotations = 0
        private set
    /** A rotation that failed part-way: no further rotation (each would delete another old file). */
    @Volatile var rotationFailed = false
        private set

    fun file(index: Int): File = File(directory, if (index == 0) "$base.jsonl" else "$base.$index.jsonl")

    /** Oldest first. */
    fun existingFiles(): List<File> = (files - 1 downTo 0).map(::file).filter(File::isFile)

    fun write(line: ByteArray) {
        if (rotationFailed) throw java.io.IOException("rotation failed earlier in this run")
        val stream = out ?: open()
        if (size > 0 && size + line.size > fileBytes) {
            rotate()
            return write(line)
        }
        stream.write(line)
        size += line.size
    }

    fun close() {
        runCatching { out?.close() }
        out = null
    }

    private fun open(): FileOutputStream {
        if (!directory.isDirectory && !directory.mkdirs()) throw java.io.IOException("cannot create diagnostics directory")
        val current = file(0)
        // A crash can leave a last line without its newline: terminate it so the next line stays whole.
        val needsNewline = current.length() > 0 && RandomAccessFile(current, "r").use { it.seek(it.length() - 1); it.read() != '\n'.code }
        val stream = FileOutputStream(current, true)
        if (needsNewline) stream.write('\n'.code)
        out = stream
        size = current.length()
        return stream
    }

    private fun rotate() {
        close()
        file(files - 1).delete()
        for (index in files - 2 downTo 0) {
            val from = file(index)
            if (from.exists() && !from.renameTo(file(index + 1))) {
                rotationFailed = true
                throw java.io.IOException("rotation failed")
            }
        }
        rotations++
        open()
    }
}

internal data class DiagnosticLogRead(
    val events: List<JSONObject>,
    val incidents: List<JSONObject>,
    val corruptLines: Int,
    val unreadable: Boolean,
)

internal class DiagnosticLog(
    private val directory: File,
    val config: DiagnosticLogConfig = DiagnosticLogConfig(),
) {
    private val events = JsonlRing(directory, "events", config.eventFileBytes, config.eventFiles)
    private val incidents = JsonlRing(directory, "incidents", config.incidentFileBytes, config.incidentFiles)
    private val dropped = AtomicLong()
    private val writeErrors = AtomicLong()
    private val written = AtomicLong()
    @Volatile private var lastError: String? = null
    /** Called once per run, on the writer thread, when the first write error happens. */
    @Volatile var onFirstError: ((String) -> Unit)? = null

    private val executor = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(config.queueLimit),
        { runnable -> Thread(runnable, "bridgey-diagnostics").apply { isDaemon = true; priority = Thread.MIN_PRIORITY } },
        // A full queue: a line is dropped (counted); a flush/read (a Future) is cancelled so its
        // caller returns at once instead of waiting out its timeout.
        { task, _ -> if (task is java.util.concurrent.Future<*>) task.cancel(false) else dropped.incrementAndGet() },
    )

    /** The last valid event of the previous run (read once, before this run writes; at most 16 KB). */
    val previousRun: JSONObject? = runCatching { lastValidLine(events.file(0)) }.getOrNull()

    /** Never blocks and never throws; a full queue drops the line (counted). */
    fun append(line: JSONObject, incident: Boolean) {
        val bytes = runCatching { (line.toString() + "\n").toByteArray(Charsets.UTF_8) }.getOrNull() ?: return
        submit {
            write(events, bytes)
            if (incident) write(incidents, bytes)
        }
    }

    /** Waits (bounded) until every line queued so far is written. False on timeout. */
    fun flush(timeoutMs: Long = 2_000): Boolean = runCatching {
        executor.submit { }.get(timeoutMs, TimeUnit.MILLISECONDS)
        true
    }.getOrDefault(false)

    /** Reads both channels on the writer thread (after everything queued so far). */
    fun read(timeoutMs: Long = 5_000): DiagnosticLogRead = runCatching {
        executor.submit<DiagnosticLogRead> {
            var corrupt = 0
            fun readRing(ring: JsonlRing): List<JSONObject> = ring.existingFiles().flatMap { file ->
                file.readLines(Charsets.UTF_8).mapNotNull { line ->
                    if (line.isBlank()) null else runCatching { JSONObject(line) }.getOrElse { corrupt++; null }
                }
            }
            DiagnosticLogRead(readRing(events), readRing(incidents), corrupt, unreadable = false)
        }.get(timeoutMs, TimeUnit.MILLISECONDS)
    }.getOrElse { DiagnosticLogRead(emptyList(), emptyList(), 0, unreadable = true) }

    /** Export metadata: sizes, limits and every way data may be missing. */
    fun status(read: DiagnosticLogRead? = null): JSONObject = JSONObject()
        .put("schema", 1)
        .put("location", "app_private_storage/files/diagnostics")
        .put("limits", JSONObject()
            .put("eventFileBytes", config.eventFileBytes).put("eventFiles", config.eventFiles)
            .put("incidentFileBytes", config.incidentFileBytes).put("incidentFiles", config.incidentFiles)
            .put("totalBytes", config.totalBytes).put("queueLimit", config.queueLimit))
        .put("files", JSONArray().apply {
            (events.existingFiles() + incidents.existingFiles()).forEach { put(JSONObject().put("name", it.name).put("bytes", it.length())) }
        })
        .put("linesWrittenThisRun", written.get())
        .put("droppedThisRun", dropped.get())
        .put("writeErrorsThisRun", writeErrors.get())
        .put("rotationsThisRun", events.rotations + incidents.rotations)
        .put("rotationFailed", events.rotationFailed || incidents.rotationFailed)
        .apply {
            lastError?.let { put("lastWriteError", it) }
            // The oldest file of a full ring is deleted on the next rotation: older history is gone.
            put("olderEventsMayBeDiscarded", events.file(config.eventFiles - 1).exists())
            put("olderIncidentsMayBeDiscarded", incidents.file(config.incidentFiles - 1).exists())
            read?.let {
                put("corruptLinesSkipped", it.corruptLines)
                if (it.unreadable) put("readError", "timeout_or_io")
            }
        }

    private fun submit(task: () -> Unit) {
        runCatching { executor.execute { runCatching(task) } }.onFailure { dropped.incrementAndGet() }
    }

    private fun write(ring: JsonlRing, bytes: ByteArray) {
        try {
            ring.write(bytes)
            if (ring === events) written.incrementAndGet()
        } catch (error: Throwable) {
            ring.close()
            lastError = error.javaClass.simpleName
            if (writeErrors.incrementAndGet() == 1L) runCatching { onFirstError?.invoke(error.javaClass.simpleName) }
        }
    }

    private fun lastValidLine(file: File): JSONObject? {
        if (!file.isFile || file.length() == 0L) return null
        val tail = RandomAccessFile(file, "r").use { raf ->
            val start = (raf.length() - 16_384).coerceAtLeast(0)
            raf.seek(start)
            ByteArray((raf.length() - start).toInt()).also(raf::readFully)
        }
        return String(tail, Charsets.UTF_8).lines().asReversed()
            .firstNotNullOfOrNull { line -> line.takeIf(String::isNotBlank)?.let { runCatching { JSONObject(it) }.getOrNull() } }
    }
}
