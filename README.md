# MyFiles

**MyFiles** — Android file manager that scans local storage and filters files by type, size, name, and date.

## Features
- Video, audio, image, document, APK, archive, and other file categories
- Multi-select category filters
- Minimum file-size filter (for example, files larger than 1 GB)
- Search by file name
- Sort by name, size, or modified date
- Open files with Android's installed apps
- On-device scanning; no account or cloud upload required

## Build
Install Flutter (stable), then run:

```bash
flutter pub get
flutter build apk --release
```

The APK is generated at `build/app/outputs/flutter-apk/app-release.apk`.

## Storage access
Android 11+ requires the user to grant **All files access** from system settings. MyFiles scans local storage only and does not upload file contents.
