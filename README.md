# PDF Desk

A Mac app that unlocks, merges and edits PDFs entirely on your Mac.

- **Unlock**: drop in locked PDFs, type the password you know, save copies that open without one.
- **Merge & Edit**: drop in PDFs or images, drag pages into order, rotate or remove them, and
  double-click a page to add text, sign, draw, highlight, redact or erase. Save as one PDF,
  optionally with a password.

- **Sign**: draw, type or import your signature once, then click to place it on any page. Signatures
  are saved only on your Mac.

- **Signatures**: check who digitally signed a PDF and whether it has changed since, or add your own
  certificate-based signature, with optional post-quantum protection.

Originals are only changed if you choose to save over them. The app is sandboxed without network
permission (`Resources/PDFDesk.entitlements`), so macOS blocks it from going online.

## Install

You need macOS 14 or later and Apple's free Command Line Tools (`xcode-select --install`).

    git clone https://github.com/srikary12/pdf-desk.git
    cd pdf-desk
    make install

This builds the app on your Mac and puts it in Applications. There's no ready-made download yet,
because the app isn't notarized by Apple.

To update, quit PDF Desk, then run `git pull && make install`. To remove it, run `make uninstall`.

## Development

    make build   # builds "PDF Desk.app" in this folder
    make test    # runs the PDF engine tests

`main` is protected, so changes go through a pull request.

## Limits

- Existing text can't be edited in place: erase it and type a replacement.
- Pages with redacted or erased areas are saved as images, so their text can't be selected.
- The Sign tool places a picture of your signature, which someone with a PDF editor could copy. For
  proof that a file hasn't changed, add a digital signature as well.
- Editing, merging or unlocking a PDF removes its digital signatures. Signing it again in the
  Signatures tab doesn't.
- New passwords must use plain English letters, numbers and symbols.

## Digital signatures

Drop a PDF on the **Signatures** tab to check or sign it, or turn on **Add a digital signature** when
saving from Merge & Edit. You can sign with:

- a certificate you create in PDF Desk, with its key kept in your Mac's Secure Enclave
- a certificate in your keychain, or a `.p12` file from a certificate authority

A certificate you create yourself proves a file hasn't changed, but not who you are. Readers will show
you as unconfirmed until they trust it. For signatures that others recognise automatically, use a
certificate from an authority they trust.

**Post-quantum protection is experimental.** It adds an ML-DSA-65 (FIPS 204) signature inside the
standard one. PDF standards don't define this yet, so other apps check only the standard signature.
The format is open and documented in [docs/SIGNATURES.md](docs/SIGNATURES.md).

Because the app never goes online, it can't check whether a certificate has been revoked or add a
trusted timestamp. Signing times come from the signer's own clock. This code hasn't had an independent
security review, so don't rely on it alone where a signature has legal or financial consequences.

## License

[MIT](LICENSE)
