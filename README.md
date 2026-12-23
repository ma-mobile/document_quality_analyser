# document_quality_analyser

Tells whether a photo of an identity document or invoice is `CLEAR`, `BLURRED`, `PARTIALLY_BLURRED`, `UNREADABLE` or `NOT_DOCUMENT`. Also checks whether a photo [works as a profile picture](#check-a-profile-photo). Runs fully offline on Android and iOS. The models are bundled. It judges image quality only: no text is read, and nothing is stored or sent.

## Install

```yaml
dependencies:
  document_quality_analyser: ^1.3.0
```

You don't need to declare any assets.

Requires Flutter 3.47 or later (this version checked on 3.47.7), Android API 24+ and iOS 15.0+. New Flutter projects already use these minimums. In an older project, check `minSdk` in `android/app/build.gradle.kts` and the iOS deployment target in Xcode.

If your app takes or picks photos on iOS, add `NSCameraUsageDescription` and `NSPhotoLibraryUsageDescription` to `Info.plist`.

## Use

```dart
import 'package:document_quality_analyser/document_quality_analyser.dart';

final service = DocumentBlurDetectionService();

try {
  final result = await service.detectDocumentQuality(imageFile);
  if (result.isAcceptable) {
    // CLEAR: continue
  } else {
    // Ask for a retake. result.quality says why.
  }
} on DocumentQualityException catch (e) {
  // Missing, corrupt or unsupported image
}

service.dispose(); // when finished
```

### Choose the document type

Pass the type of document the user is uploading, and the matching model is used:

```dart
await service.detectDocumentQuality(file, documentType: DocumentType.identity);
await service.detectDocumentQuality(file, documentType: DocumentType.invoice);
```

Without `documentType`, the service uses `identity`, or the type given to its constructor. The type is not detected from the image: your app must pass it.

Create one service and reuse it. Each model loads on first use; `initialize(documentType: ...)` loads one early.

| Result field | Meaning |
|---|---|
| `quality` | One of the five classes |
| `confidence` | Model score of that class, 0 to 1 |
| `scores` | Scores of all five classes |
| `isAcceptable` | `quality` is `CLEAR` |
| `isConfident` | `confidence` reaches `thresholds.minimum` |

`CLEAR` needs a score of 0.95 for identity documents and 0.90 for invoices by default. Lower it for fewer retakes, at the cost of accepting more blurred documents:

```dart
DocumentBlurDetectionService(
  thresholds: const DocumentQualityThresholds(clear: 0.90),
);
```

## Check a profile photo

```dart
final service = ProfilePhotoService();

final result = await service.check(imageFile);
if (result.isSuitable) {
  // Use the photo
} else {
  // Show advice for result.issues.first
}

service.dispose(); // when finished
```

| Issue | Meaning |
|---|---|
| `noFace` | No face found |
| `multipleFaces` | More than one prominent face; small background faces are ignored |
| `faceTooSmall`, `faceCutOff`, `faceOffCenter` | Framing |
| `faceTilted`, `faceTurned` | Head not level, or turned well away |
| `tooDark`, `tooBright`, `blurred`, `lowResolution` | Quality of the face area |

The defaults suit a casual avatar. Pass `ProfilePhotoLimits` to change them; `result.measurements` holds the values they are compared with. Failures throw `ProfilePhotoException`.

- The limits were set with edited versions of **one** real portrait. Try them on varied photos of your own users, including different skin tones, ages and head coverings, before you block anyone. Let people continue or ask for a review.
- It finds faces but does not recognise people, and does not prove that someone is present.
- It does not detect sunglasses, masks, drawings, photos of screens or ID cards, closed eyes, looking up or down, or offensive content.
- `faceTurned` is a rough estimate that was not tested on turned faces.

## Limitations of the document models

**Both document models were trained and tested on synthetic documents only.** Test real photos, with consent, before release.

| On unseen synthetic images | Identity | Invoice |
|---|---|---|
| Accuracy | 92.8% | 85.6% |
| Bad documents accepted as `CLEAR` | 4.3% | 8.3% |
| Clear documents rejected | 6.0% | 14.0% |

- Partial blur is the weakest class: about 1 in 8 identity documents and 1 in 4 invoices with partial blur still pass as `CLEAR`.
- The identity model does not reliably reject other paperwork: it accepted 54 of 100 clear invoices. The invoice model accepted 1 of 100 clear identity documents.
- Letters, contracts, bank cards and book pages were not trained and may pass.
- Images only. Convert PDF pages to images first.
- It does not read text or check authenticity, expiry, totals or document type.

## Test

```
flutter test
cd example
flutter test integration_test -d <device id>
```

## Licences

This package is MIT licensed. The bundled face detector, [MediaPipe BlazeFace](https://ai.google.dev/edge/mediapipe/solutions/vision/face_detector) by Google, is licensed under Apache 2.0, as is `flutter_litert`. Flutter adds these licences to your app's licence page.
