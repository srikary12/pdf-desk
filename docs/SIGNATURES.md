# Signature format

PDF Desk writes ordinary PDF signatures. A **Hybrid** signature adds one extra field that other software
can ignore. This page is for anyone who wants to check or produce the same files.

## Standard signature

| Part | Value |
| --- | --- |
| Filter / SubFilter | `Adobe.PPKLite` / `ETSI.CAdES.detached` |
| Container | Detached CMS `SignedData` (RFC 5652) with one signer |
| Digest | SHA-256 |
| Algorithm | ECDSA P-256 for certificates made in PDF Desk; RSA (PKCS #1 v1.5) or ECDSA for others |
| Signed attributes | content-type, message-digest, signing-certificate-v2 |

It follows the PAdES baseline (B-B) structure but hasn't been run through a conformance checker. The
signature field is invisible. Files are extended with an incremental update, so earlier bytes, and
earlier signatures, are untouched.

## Hybrid: the post-quantum layer (experimental)

One more **signed** attribute in the CMS signer info:

    OID    2.25.186825152113272424008361669828192883999
    Value  ContentInfo

The value is a complete detached CMS signature following RFC 9882:

- computed over the same bytes as the standard signature (the PDF's `ByteRange`)
- algorithm ML-DSA-65 (`2.16.840.1.101.3.4.3.18`), pure mode, empty context, no parameters
- digest SHA-512, with signed attributes including CMS algorithm protection (RFC 6211)
- with a self-signed ML-DSA-65 certificate (RFC 9881), one per signing certificate

Because the attribute is signed, the layer can't be removed or replaced without breaking the standard
signature. It isn't an unsigned attribute because Apple's `CMSDecoder` rejects signatures that contain
unknown ones.

**What it protects.** If ECDSA or RSA is broken in future, the ML-DSA signature still shows that the
content is what the holder of that ML-DSA key signed. An attacker who can forge the standard signature
could also leave the layer out, so for an unknown signer its absence is not evidence either way.

The link between the ML-DSA key and a person rests on the standard signature, or on having recorded the
ML-DSA certificate beforehand. PDF Desk records it when you remember a signer whose file has one. After
that, a file from the same standard certificate with no layer, or with a different ML-DSA certificate,
is shown as a warning. The recording is only as good as the standard signature on the day you made it.

This is not a standard. When ISO defines post-quantum signatures for PDF, PDF Desk should adopt that.
The IETF is also drafting composite signatures, which merge both algorithms into one. They aren't used
here because apps that don't know them can't check any part of the signature.

## Post-quantum only

The main signature is ML-DSA-65, following RFC 9882 as above, in an otherwise ordinary PDF signature.
PDF Desk writes ML-DSA-65 and verifies ML-DSA-65 and ML-DSA-87.

### Checking it with OpenSSL 3.5 or later

`signature.der` is the PDF's `/Contents` value and `content.bin` is the bytes covered by `ByteRange`.

    openssl cms -verify -binary -inform DER -in signature.der -content content.bin -noverify

Extract the attribute's value and run the same command on it to check the ML-DSA signature.
`-noverify` skips the certificate chain only, not the signature.

## What the verifier checks

- `ByteRange` starts at 0 and leaves out only the signature value itself
- the digest, the signature, and that signing-certificate-v2 names the signer's certificate
- the post-quantum layer, if present
- anything added after signing. Only invisible signature fields count as harmless; everything else is
  reported as a change
- the certificate chain against macOS's trusted roots, at the claimed signing time, without going online

Not checked: revocation and timestamps. SHA-1 signatures are reported as outdated.
