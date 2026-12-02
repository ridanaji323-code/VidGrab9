# VidGrab

Application iOS (SwiftUI, iOS 15+) dyal telechargement dyal videos w sawt, mdiyyra l TrollStore (IPA ghir mwqe3).

## Chno kayn f l'app

- **Browser tab**: متصفح داخلي. ملي page كتحمل ملف (mp4 / mov / webm / mp3 / m4a / m3u8) كيبان زر عائم فيه العدد. كتفتحو وكتشوف لكل ملف **النوع (Video / Audio / Stream)** و**الحجم**، وعندك فلتر All / Video / Audio وزر **Download all**.
- **Downloads tab**: لصق lien مباشر (mp4, mp3, m3u8...)، progress، **Pause / Resume / Retry / Cancel**، وتحميل عدة ملفات فنفس الوقت.
- **Extract audio**: على أي فيديو mp4 / m4v / mov، swipe لليسار > **Audio** (ولا long-press > Extract audio). كيخرج ملف `.m4a` حدا الفيديو.
- **HLS (.m3u8)**: كيحمل الـ playlist، كيختار أعلى جودة ف master playlist، كيدعم AES-128، وكيجمع segments ف ملف واحد (`.mp4` للـ fMP4، `.ts` للـ MPEG-TS).
- الملفات ف `Documents/Downloads` وكتبان ف تطبيق **Files**. Swipe لليمين = Share / Save Video.

## حدود

- **YouTube**: ما كاينش (streams blob/DASH + شروط الاستعمال).
- **DRM** (SAMPLE-AES / FairPlay / Widevine) ما كيتحملش.
- **.ts / .webm / .mkv**: iOS ما كيشغلهمش، كيتحلو ف Share sheet باش تفتحهم ب VLC. Extract audio كيخدم غير على mp4 / m4v / mov.
- HLS اللي فيه audio منفصل عن video ممكن يتحمل بلا صوت.
- التحميل كيتوقف إلا سديتي التطبيق (خليه مفتوح). إلا تسد التطبيق، التحميلات الجارية كتضيع.

## كيفاش تخرج IPA ب GitHub

1. ارفع المشروع كامل لـ repo (بما فيه `.github/workflows/build.yml`).
2. **Actions** > **Build IPA** > **Run workflow** (ولا غير commit ل main).
3. ملي يسالي حمل artifact `VidGrab-ipa`، فكو، وحل `VidGrab.ipa` ب **TrollStore**.

الـ IPA كيتبنى **بلا signing**، TrollStore هو اللي كيوقعو.

## Structure

```
project.yml                  # XcodeGen config
Sources/
  VidGrabApp.swift           # App + TabView
  Media.swift                # MediaKind, MediaInfo, MediaFiles
  DownloadManager.swift      # file downloads, pause/resume, audio extraction
  HLS.swift                  # m3u8 parser + AES-128 decrypt
  DownloadsView.swift        # list, player, share
  BrowserView.swift          # WKWebView + media sniffer + found sheet
.github/workflows/build.yml  # build IPA
```
