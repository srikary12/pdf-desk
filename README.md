# PDF Desk

A Mac app that unlocks, merges and edits PDFs entirely on your Mac.

- **Unlock**: drop in locked PDFs, type the password you know, save copies that open without one.
- **Merge & Edit**: drop in PDFs or images, drag pages into order, rotate or remove them, and
  double-click a page to add text, sign, draw, highlight, redact or erase. Save as one PDF,
  optionally with a password.

- **Sign**: draw, type or import your signature once, then click to place it on any page. Add a
  certificate-based digital signature too, with optional post-quantum protection. Signatures are
  saved only on your Mac.

- **Verify**: check who digitally signed a PDF and whether it has changed since.

**Move To** sends a file from one tab to the next, so you can unlock, edit and sign it in one go
without saving a copy at each step.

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

To check the app by hand, follow [docs/TESTING.md](docs/TESTING.md).

`main` is protected, so changes go through a pull request. Each one is built and tested automatically on
macOS 26 (Apple silicon and Intel) and macOS 15.

## Problems and ideas

[Open an issue](https://github.com/srikary12/pdf-desk/issues/new/choose). Issues are public, so don't attach
private documents. For security problems, use the private option on that page.

## Limits

- Existing text can't be edited in place: erase it and type a replacement.
- Pages with redacted or erased areas are saved as images, so their text can't be selected.
- The Sign tool places a picture of your signature, which someone with a PDF editor could copy. For
  proof that a file hasn't changed, add a digital signature as well.
- Editing, merging or unlocking a PDF removes its digital signatures. Signing it again in the
  Sign tab doesn't, as long as you don't place anything on its pages.
- New passwords must use plain English letters, numbers and symbols.

## Digital signatures

Drop a PDF on the **Sign** tab to sign it or the **Verify** tab to check it, or turn on **Add a digital signature** when
saving from Merge & Edit. You can sign with:

- a certificate you create in PDF Desk, with its key kept in your Mac's Secure Enclave
- a certificate in your keychain, or a `.p12` file from a certificate authority

A certificate you create yourself proves a file hasn't changed, but not who you are. Readers will show
you as unconfirmed until they trust it. For signatures that others recognise automatically, use a
certificate from an authority they trust.

You choose the kind of signature each time:

| | Works in other PDF apps | Designed to withstand quantum computers |
| --- | --- | --- |
| Standard (ECDSA or RSA) | Yes | No |
| **Hybrid** (standard + ML-DSA-65) | Yes, they check the standard part | Yes, checked by PDF Desk |
| Post-quantum only (ML-DSA-65) | Mostly not yet | Yes |

When you remember a signer, PDF Desk also records their post-quantum key. It then warns you if a later
file from them leaves that part out or uses a different key.

**Post-quantum signing is experimental** and needs macOS 26 or later. It uses ML-DSA-65 (FIPS 204).
PDF standards don't define it yet; the hybrid format is open and documented in
[docs/SIGNATURES.md](docs/SIGNATURES.md).

Because the app never goes online, it can't check whether a certificate has been revoked or add a
trusted timestamp. Signing times come from the signer's own clock. This code hasn't had an independent
security review, so don't rely on it alone where a signature has legal or financial consequences.

## License

[MIT](LICENSE)
