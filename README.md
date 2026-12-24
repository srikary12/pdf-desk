# PDF Desk

A Mac app that unlocks, merges and edits PDFs entirely on your Mac.

- **Unlock**: drop in locked PDFs, type the password you know, save copies that open without one.
- **Merge & Edit**: drop in PDFs or images, drag pages into order, rotate or remove them, and
  double-click a page to add text, sign, draw, highlight, redact or erase. Save as one PDF,
  optionally with a password.

- **Sign**: draw, type or import your signature once, then click to place it on any page. Signatures
  are saved only on your Mac.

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
- Signing places a picture of your signature. It isn't a certificate-based digital signature, and
  someone with a PDF editor could copy it, as with any signed PDF.
- Existing digital signatures don't survive any change to a PDF, including unlocking.
- New passwords must use plain English letters, numbers and symbols.

## License

[MIT](LICENSE)
