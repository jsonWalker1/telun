#!/bin/sh
# Rebuild security-knowledge/_cache/ (not in Git) from the URLs in sources.yaml.
# PDFs are verified against the pinned SHA-256; a mismatch means the publisher
# changed the file: do not use it until sources.yaml and the section maps are updated.
# Text extraction needs pypdf (python3 -m pip install pypdf); text hashes can differ
# with another pypdf version — tools/verify.py reports that.
set -eu
cd "$(dirname "$0")/.."
mkdir -p _cache/nist
fetch() { # url file sha256
  curl -sfSL -o "_cache/nist/$2" "$1"
  got=$(shasum -a 256 "_cache/nist/$2" | cut -d' ' -f1)
  if [ "$got" != "$3" ]; then echo "SHA-256 MISMATCH: $2 ($got)"; exit 1; fi
  python3 tools/extract_pdf_text.py "_cache/nist/$2" "_cache/nist/${2%.pdf}.txt"
  echo "ok $2"
}
fetch https://nvlpubs.nist.gov/nistpubs/Legacy/SP/nistspecialpublication800-38d.pdf nistspecialpublication800-38d.pdf d99f3921ccebca049e7522426553aba071dae14ec3d5b6041e8c111a6cb57bba
fetch https://nvlpubs.nist.gov/nistpubs/SpecialPublications/NIST.SP.800-56Ar3.pdf NIST.SP.800-56Ar3.pdf 6b315e3a91012981f9a88ad62c97ea7d4b170a7746e713f34dd29538ee46f403
fetch https://nvlpubs.nist.gov/nistpubs/SpecialPublications/NIST.SP.800-56Cr2.pdf NIST.SP.800-56Cr2.pdf 668a8ad181a299afe1d8becc0062b1e00e8f9db402ecb291456f6fa3aa4cf85e
fetch https://nvlpubs.nist.gov/nistpubs/SpecialPublications/NIST.SP.800-57pt1r5.pdf NIST.SP.800-57pt1r5.pdf cc32391022c1382ac7c91490f6bcc8838e0f889925270da23ef4e800e2ecb7ad
fetch https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.186-5.pdf NIST.FIPS.186-5.pdf fbb9c7c2ba442f03c57b63b43c888311903c9d0f29f89b06efdebd9b619140c5
fetch https://nvlpubs.nist.gov/nistpubs/SpecialPublications/NIST.SP.800-90Ar1.pdf NIST.SP.800-90Ar1.pdf d58e3dac4aaa5971c9a6a20a9bd5c13e2f1930cd1a199c0c00f768e7327355e2
python3 tools/verify.py
