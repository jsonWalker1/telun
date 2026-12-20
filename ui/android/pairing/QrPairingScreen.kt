package dev.bridgey.android

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.util.concurrent.Executors

// QR PAIRING V1 PHASE 2 - the phone's QR screens (docs/QR_PAIRING_V1.md §10.2, §10.3, §10.6). The camera
// runs only while the state is Scanning, on this screen; decoded text goes only to
// PairingCoordinator.onQrScanned (N7) and is never logged or shown (OQ-11).

@Composable
internal fun QrPairingScreen(pairing: PairingCoordinator, state: QrPhoneState, modifier: Modifier = Modifier) {
    val copy = QrPhoneCopy.make(state)
    Surface(modifier.fillMaxSize()) {
        Column(
            Modifier.fillMaxSize().padding(24.dp).semantics { paneTitle = copy.title },
            verticalArrangement = Arrangement.spacedBy(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            when (state) {
                is QrPhoneState.Scanning -> CameraGate(pairing)
                is QrPhoneState.Connecting, is QrPhoneState.Finishing -> CircularProgressIndicator()
                else -> Unit
            }
            Text(copy.title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center,
                modifier = Modifier.semantics { heading() })
            val code = when (state) {
                is QrPhoneState.CheckCode -> state.code
                is QrPhoneState.ConfirmReplace -> state.code
                else -> null
            }
            copy.detail?.let {
                Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            }
            // Variant B (review 7): the code is a small label after the main text, read digit by digit.
            code?.let {
                Text(
                    "Check code ${QrPhoneCopy.shownCode(it)}",
                    fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { contentDescription = QrPhoneCopy.spokenCode(it) },
                )
            }
            Spacer(Modifier.weight(1f))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.End)) {
                copy.secondary?.let { label -> OutlinedButton(onClick = pairing::closeQr) { Text(label) } }
                copy.primary?.let { label ->
                    Button(onClick = {
                        when (state) {
                            is QrPhoneState.ConfirmReplace -> pairing.confirmQrReplace()
                            is QrPhoneState.Failed -> pairing.restartQrScan()
                            else -> pairing.closeQr()
                        }
                    }) { Text(label) }
                }
            }
        }
    }
}

/** Camera permission (§10.2): rationale, denied → settings, no camera → message. */
@Composable
private fun CameraGate(pairing: PairingCoordinator) {
    val context = LocalContext.current
    val hasCamera = remember { context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) }
    var granted by remember { mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) }
    var denied by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        granted = ok
        denied = !ok
    }
    when {
        !hasCamera -> Notice("This phone has no camera", null, null)
        granted -> CameraPreview(onText = pairing::onQrScanned)
        denied -> Notice("Camera access is off", "${ProductName.DISPLAY} uses the camera only to scan the pairing code on your Mac.", "Open settings") {
            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
        }
        else -> Notice("Allow camera?", "${ProductName.DISPLAY} uses the camera only to scan the pairing code on your Mac. Nothing is recorded or sent.", "Continue") {
            launcher.launch(Manifest.permission.CAMERA)
        }
    }
}

@Composable
private fun Notice(title: String, detail: String?, action: String?, onAction: () -> Unit = {}) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        detail?.let { Text(it, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodySmall) }
        action?.let { Button(onClick = onAction) { Text(it) } }
    }
}

/** CameraX preview + one analysis use case decoding QR codes with ZXing; unbound when it leaves the screen. */
@Composable
private fun CameraPreview(onText: (String) -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val previewView = remember { PreviewView(context) }
    val executor = remember { Executors.newSingleThreadExecutor() }
    DisposableEffect(lifecycleOwner) {
        val providerFuture = ProcessCameraProvider.getInstance(context)
        // Both run on the main thread: a provider that arrives after the screen left never binds (camera
        // off outside the scanner).
        var disposed = false
        var bound: Pair<ProcessCameraProvider, Array<androidx.camera.core.UseCase>>? = null
        providerFuture.addListener({
            if (disposed) return@addListener
            val cameraProvider = providerFuture.get()
            val preview = Preview.Builder().build().also { it.surfaceProvider = previewView.surfaceProvider }
            val analysis = ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
            val decoder = QrFrameDecoder()
            analysis.setAnalyzer(executor) { image -> image.use { decoder.decode(it)?.let(onText) } }
            runCatching {
                cameraProvider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis)
                bound = cameraProvider to arrayOf(preview, analysis)
            }
        }, ContextCompat.getMainExecutor(context))
        onDispose {
            disposed = true
            bound?.let { (cameraProvider, useCases) -> cameraProvider.unbind(*useCases) }
            executor.shutdown()
        }
    }
    Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(20.dp))) {
        AndroidView(factory = { previewView }, modifier = Modifier.fillMaxSize().semantics { contentDescription = "Camera viewfinder" })
    }
}

/** ZXing over the luminance (Y) plane of a CameraX frame; QR codes only. Returns the raw text. */
internal class QrFrameDecoder {
    private val reader = QRCodeReader()
    private val hints = mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))

    fun decode(image: ImageProxy): String? {
        val plane = image.planes.firstOrNull() ?: return null
        val buffer = plane.buffer.duplicate().also { it.rewind() }
        val data = ByteArray(buffer.remaining()).also(buffer::get)
        return decode(data, plane.rowStride, image.width, image.height)
    }

    fun decode(luminance: ByteArray, rowStride: Int, width: Int, height: Int): String? = runCatching {
        // The last row of a CameraX plane may stop at `width`: pad to rowStride × height for ZXing.
        val data = if (luminance.size >= rowStride * height) luminance else luminance.copyOf(rowStride * height)
        val source = PlanarYUVLuminanceSource(data, rowStride, height, 0, 0, width, height, false)
        reader.decode(BinaryBitmap(HybridBinarizer(source)), hints).text
    }.getOrNull().also { reader.reset() }
}
