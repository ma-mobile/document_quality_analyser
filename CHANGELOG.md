## 1.3.0

- Added `ProfilePhotoService`, which finds profile photos without exactly one clear, well-lit face. It uses Google's open-source BlazeFace model (Apache 2.0). Document checks are unchanged.

## 1.2.1

- Updated the repository link. No code changes.

## 1.2.0

- `detectDocumentQuality` and `initialize` accept a `documentType`, so one service can use every model.

## 1.1.0

- Added `DocumentType.invoice` with its own model. Existing identity code works unchanged.

## 1.0.0

- First release: `DocumentBlurDetectionService` with the bundled model.
