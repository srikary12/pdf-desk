# Testing PDF Desk by hand

How to set up PDF Desk on a Mac and check everything it does. Allow about an hour. Use only the sample
files below, never real documents, so you can safely share anything that goes wrong.

Steps marked **★** haven't been tried by hand yet, only by automated tests or not at all. If you're short
of time, do those first.

## 1. What you need

| Your Mac | What you can test |
| --- | --- |
| macOS 26 or later | Everything |
| macOS 15 | Everything except post-quantum signing |
| macOS 14 | The same, but skip 7.15 to 7.20 |

An Apple silicon Mac is best. Intel Macs haven't been tested, so results from one are especially useful.

It also helps to have the free [Adobe Acrobat Reader](https://get.adobe.com/reader/) for section 8.

## 2. Install it

1. Open **Terminal** and install Apple's free Command Line Tools. If it says they're already installed,
   carry on. For post-quantum signing they must be version 26 or later; update them in
   **System Settings › General › Software Update**.

   ```bash
   xcode-select --install
   ```

2. Download the code, build the app and put it in Applications. This usually takes under a minute.

   ```bash
   git clone https://github.com/srikary12/pdf-desk.git && cd pdf-desk && make install
   ```

   It should end with `Installed: /Applications/PDF Desk.app`.

3. Run the automated tests. The last line should be `ALL PASSED`.

   ```bash
   make test
   ```

4. Open **PDF Desk** from Applications. It should open without a security warning and show four tabs:
   **Unlock**, **Merge & Edit**, **Sign** and **Verify**.

Keep this Terminal window open. If you need to come back to the folder later, use `cd` to get there first.

## 3. Make the sample files

Paste this whole block into Terminal. It creates a folder called **PDF Desk test** on your desktop.

```bash
(
mkdir -p ~/Desktop/"PDF Desk test" && cd ~/Desktop/"PDF Desk test" || exit
for p in 1 2 3; do printf 'Rental agreement, page %s\n\nTest account 1234 5678\n' $p; [ $p -lt 3 ] && printf '\f'; done > agreement.txt
printf 'Invoice\n\nTotal due: 500\n' > invoice.txt
for f in agreement invoice; do /usr/sbin/cupsfilter $f.txt > $f.pdf 2>/dev/null; rm $f.txt; done
sips -s format png invoice.pdf --out photo.png >/dev/null
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=Test Company Signer" -keyout key.pem -out cert.pem 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -out certificate.p12 -passout pass:test1234
rm key.pem cert.pem; ls
)
```

You should now have:

| File | What it is |
| --- | --- |
| `agreement.pdf` | 3 pages |
| `invoice.pdf` | 1 page |
| `photo.png` | A picture of the invoice |
| `certificate.p12` | A test signing certificate. Its password is `test1234` |

Save everything you make during testing in this folder too.

## 4. Merge & Edit

| # | Do this | You should see |
| --- | --- | --- |
| 4.1 | Open **Merge & Edit**. Drag in `agreement.pdf`, `invoice.pdf` and `photo.png` | 5 pages, with each file in its own colour |
| 4.2 | Drag the invoice page to the front | A blue line shows where it will land, then the numbers update |
| 4.3 | Click a page, then **Rotate Right** in the toolbar. Press ⌘Z | It turns, then turns back |
| 4.4 | Hover over a page and click its ✕. Press ⌘Z | The page goes, then returns |
| 4.5 ★ | Click the ✕ on `photo.png` in the bar at the top | Only that file's page goes. The file is still in your folder |
| 4.6 | Double-click an agreement page. Choose **Text**, click the page and type a few words | The text appears where you clicked |
| 4.7 | On the same page, try **Draw** and **Highlight**. Choose **Select** and drag one of them | It moves |
| 4.8 | Go to another agreement page. Choose **Redact** and drag over the account number | The number is covered in black |
| 4.9 | Click **Save PDF…**, then **Save…**. Name it `merged.pdf` | The sheet warns that redacted pages are saved as images. Finder shows the file |
| 4.10 | Open `merged.pdf` in Preview. Try to select or search for the redacted number | You can't on that page. On the other agreement pages you can |
| 4.11 | Start typing new text on a page and, without clicking away, press ⌘S. Save it as `typed.pdf` | The new text is in the saved file |
| 4.12 | Change something, then press ⌘Q | It asks **Quit without saving?** Choose **Cancel** |

## 5. Unlock

First make a locked file. In **Merge & Edit**, remove everything, add `agreement.pdf` and click
**Save PDF…**. Turn on **Protect with a password**, enter `test1234` twice and save it as `locked.pdf`.
Then remove the pages.

| # | Do this | You should see |
| --- | --- | --- |
| 5.1 | Open `locked.pdf` in Preview | It asks for a password |
| 5.2 | In the **Unlock** tab, drop in `locked.pdf`, type `wrong` and click **Unlock & Save…** | "That password didn't work" |
| 5.3 | Type `test1234` and save | A new `locked (unlocked).pdf` opens in Preview without a password. `locked.pdf` still asks for one |
| 5.4 | Drop in `invoice.pdf` | "Not protected, nothing to do" |
| 5.5 ★ | Click the ✕ on a row, then click **Clear List** | The row goes, then the rest. No files are deleted |
| 5.6 | Drop `locked.pdf` into **Merge & Edit** | It asks for the password, then adds the pages |
| 5.7 | Drop `locked.pdf` into **Sign** | It says the file is protected and offers **Go to Unlock** |

If you have a PDF locked by another app, try one, but don't share it if it's private.

## 6. Move files between tabs ★

This checks that you can do everything in one go without saving a copy at each step.

| # | Do this | You should see |
| --- | --- | --- |
| 6.1 ★ | In **Unlock**, add `locked.pdf`, type the password, then choose **Unlock & Move To › Merge & Edit** | Its pages open there. No unlocked copy is saved |
| 6.2 ★ | Add some text to a page, then go back to **All Pages** and click **Move to Sign** | The file opens in **Sign** with your text on it |
| 6.3 ★ | Choose **Move To › Merge & Edit** | It goes back, text included |
| 6.4 ★ | Open `agreement.pdf` in **Verify**, then choose **Move To › Sign** | It opens in **Sign** |

## 7. Sign and verify

### Your signature on the page

| # | Do this | You should see |
| --- | --- | --- |
| 7.1 ★ | Drag `agreement.pdf` onto the **Sign** tab's page | It opens ready to sign |
| 7.2 | Click **New Signature…**. Make one with **Draw** and another with **Type** | Both appear at the top right |
| 7.3 | Click the page to place one. Drag it, then drag a corner | It moves, and resizes without stretching |
| 7.4 | Click **Sign & Save…**. When it asks about a digital signature, leave **No** chosen and save as `visible.pdf` | The signature is in the right place in Preview |
| 7.5 | Quit and reopen PDF Desk, then open `agreement.pdf` in **Sign** | Your saved signatures are still there |

### Digital signatures

Open the untouched `agreement.pdf` in **Sign** each time, unless the step says otherwise. Don't place
anything on the page.

**If your Mac can't do post-quantum signing**, choose **Standard** wherever a step says **Hybrid**, but keep
the same file names. Ignore what the steps say about post-quantum, and skip 7.10 and 7.19.

| # | Do this | You should see |
| --- | --- | --- |
| 7.6 | Click **Sign & Save…**, then **Create Certificate…**. Use the name `Test Person` | It's selected under **Sign as** |
| 7.7 ★ | Click each choice under **Security** | The explanation below changes. **Hybrid** is recommended. On an older Mac you can't change it, and it says why |
| 7.8 | Sign with **Hybrid** and save as `hybrid.pdf` | **Verify** opens by itself: green, "Signed by you, Test Person", nothing has changed, and the post-quantum part checks out too |
| 7.9 | Sign with **Standard** and save as `standard.pdf` | Green, with no mention of post-quantum |
| 7.10 | Sign with **Post-quantum only** and save as `pq-only.pdf` | Green, "Signed with post-quantum security (ML-DSA-65)" |
| 7.11 | Open `hybrid.pdf` in **Sign**. Sign it again and save as `twice.pdf` | 2 signatures. The first says only more signatures have been added since |
| 7.12 | Open `hybrid.pdf` in **Sign**, place a signature on the page and click **Sign & Save…** | It warns that the saved copy won't keep the earlier signature. Click **Cancel** |
| 7.13 | Open `invoice.pdf` in **Verify** | "This PDF isn't digitally signed." |

### Catching a changed file

This changes one byte in a copy of the signed file:

```bash
cd ~/Desktop/"PDF Desk test" && cp hybrid.pdf changed.pdf && printf X | dd of=changed.pdf bs=1 seek=12 conv=notrunc 2>/dev/null; cd -
```

| # | Do this | You should see |
| --- | --- | --- |
| 7.14 | Open `changed.pdf` in **Verify** | Red: "The signed content was changed. Don't rely on this signature." |

**If 7.14 isn't red, stop and report it straight away.**

### Someone else's signature

| # | Do this | You should see |
| --- | --- | --- |
| 7.15 | Open `agreement.pdf` in **Sign**, click **Sign & Save…**, then **Use a .p12 File…**. Choose `certificate.p12` and type a wrong password | "That password doesn't open this file." |
| 7.16 | Use `test1234`. Sign with **Hybrid** and save as `company-hybrid.pdf`. Repeat with **Standard** as `company-standard.pdf` | Both are green. **Post-quantum only** isn't offered for this certificate |
| 7.17 | Quit and reopen PDF Desk. Open `company-hybrid.pdf` in **Verify** | Orange: "Signed as Test Company Signer, not confirmed" |
| 7.18 | Click **Remember This Signer…**, then **Remember** | It turns green and says the post-quantum key matches the one on record |
| 7.19 | Open `company-standard.pdf` in **Verify** | Orange: it says the post-quantum part you'd expect is missing |
| 7.20 | Click **Forget This Signer** | It goes back to "not confirmed" |

## 8. Other PDF apps ★

We don't know yet how Acrobat shows these files, so please send a screenshot of each one, even if it
looks fine.

| # | Open this in Acrobat Reader | What we expect |
| --- | --- | --- |
| 8.1 ★ | `standard.pdf` | It says the signer's identity is unknown or not trusted, but **not** that the file was changed |
| 8.2 ★ | `hybrid.pdf` | The same as `standard.pdf` |
| 8.3 ★ | `pq-only.pdf` | It may say it can't check the signature, or call it invalid. That's a known limit |
| 8.4 ★ | `changed.pdf` | It says the file was changed or the signature is invalid |

Also open `hybrid.pdf` and `pq-only.pdf` in Preview. The pages should look normal.

## 9. Privacy and updating

| # | Do this | You should see |
| --- | --- | --- |
| 9.1 | Turn Wi-Fi off, then merge, sign and verify something | Everything works |
| 9.2 | Run `codesign -d --entitlements - "/Applications/PDF Desk.app"` | It lists `app-sandbox` and `files.user-selected.read-write`, and nothing about `network` |
| 9.3 | With PDF Desk open, run `make install` in the `pdf-desk` folder | It refuses and asks you to quit first |
| 9.4 | Quit, then run `git pull && make install` | It installs. Your signatures and certificate are still there |

## 10. Report what you find

[Open an issue](https://github.com/srikary12/pdf-desk/issues/new/choose) and choose **Report a problem**. It's
public, so attach only files made from the samples. Include:

- the step number, what you did, what you expected and what happened
- a screenshot, if you can see the problem
- the output of this command, run in the `pdf-desk` folder:

```bash
git log -1 --format='Version %h'; sw_vers -productVersion; sysctl -n machdep.cpu.brand_string; swiftc --version 2>/dev/null | head -1
```

If everything works, please say so, and mention which macOS version you used.

These are known limits, so there's no need to report them: existing text in a PDF can't be edited in
place, editing or merging a signed PDF removes its signature, and PDF Desk can't check whether a
certificate has been cancelled because it never goes online.

## 11. Clean up

1. In **Sign**, right-click each test signature and choose **Delete Signature…**.
2. Open any PDF there, click **Sign & Save…**, choose `Test Person` and click **Delete…**.
3. Quit PDF Desk and run `make uninstall`, if you don't want to keep it.
4. Move the **PDF Desk test** folder to the Trash.
