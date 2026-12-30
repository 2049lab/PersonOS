Save pages, selections and screenshots from Chrome to your Mac, even offline. No account or paired host required.

## Downloads

{{downloads}}

The Mac app is signed and notarized. The extension requires **Developer mode**. Chrome Web Store review was pending at release.

Use `brew install 2049lab/tap/personos` for the current Mac release or the DMG above for this build.

## What’s new

- **Chrome** — Add notes and tags as you clip. Search your last 50 clips in the side panel or open the full library on your Mac.
- **Mac** — Browse collectors by category, check for updates and manage file imports separately from connected accounts.

**Back up your library before upgrading.** Preview and development builds share the same data. Use the signed app above, as source builds may use a different extension ID.

<details>
<summary><strong>Set up Mac and Chrome</strong></summary>

1. Quit PersonOS, drag the app to Applications and eject the DMG. Open PersonOS from Applications and unlock with Touch ID. Skip this step if you already have this signed build.
2. In **Connectors → Browser clips → Connection settings**, allow browser access and click **Install in Chrome**. Close the store tab if unavailable. The Mac interface is in Simplified Chinese.
3. Extract the ZIP to a permanent folder. In `chrome://extensions`, turn on **Developer mode**, click **Load unpacked** and select the folder containing `manifest.json`. For Dia, register its connector separately and use its extension manager.
4. Select text on a webpage, open PersonOS in Chrome, check **More → Connected** and click **Save**.

The extension follows Chrome’s language (English or Simplified Chinese). Automatic saving is off by default. Ordinary browsing is never logged. To sync clips across devices, install a compatible version of PersonOS Node separately.

Manual installs receive no store updates. Before switching to the store, remove the unpacked copy. This clears extension settings and logs. Your Mac keeps all saved clips.

</details>

<details>
<summary><strong>Verify downloads</strong></summary>

Run each command in the folder containing the file and its checksum.

{{checksums}}

Build {{build}} supports extension {{chrome_version}} and bundles {{bundled_chrome}} for development. GitHub’s source archives cover [the base commit]({{revision_url}}). They omit connector and sync changes needed to reproduce the signed build.

</details>

[Compare tags]({{compare_url}}) · [Extension privacy policy](https://github.com/2049lab/personos-hub/blob/main/docs/browser-privacy.md) · [Report an issue](https://github.com/2049lab/PersonOS/issues)
