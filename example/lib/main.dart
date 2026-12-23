import 'dart:io';

import 'package:document_quality_analyser/document_quality_analyser.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

void main() => runApp(const MaterialApp(home: DocumentCheckPage()));

class DocumentCheckPage extends StatefulWidget {
  const DocumentCheckPage({super.key});
  @override
  State<DocumentCheckPage> createState() => _DocumentCheckPageState();
}

class _DocumentCheckPageState extends State<DocumentCheckPage> {
  final _service = DocumentBlurDetectionService();
  final _profileService = ProfilePhotoService();

  /// Null checks a profile photo.
  DocumentType? _type = DocumentType.identity;
  File? _image;
  DocumentQualityResult? _result;
  ProfilePhotoResult? _profile;
  String? _error;
  bool _busy = false;

  static const _advice = {
    DocumentQuality.CLEAR: 'Looks good.',
    DocumentQuality.BLURRED: 'Blurred. Hold steady and tap to focus.',
    DocumentQuality.PARTIALLY_BLURRED: 'Part of the document is unclear.',
    DocumentQuality.UNREADABLE: 'Unreadable. Move closer and add light.',
    DocumentQuality.NOT_DOCUMENT: 'This is not the expected document.',
  };

  static const _profileAdvice = {
    ProfilePhotoIssue.noFace: 'No face found.',
    ProfilePhotoIssue.multipleFaces: 'Only one person should be in the photo.',
    ProfilePhotoIssue.faceTooSmall: 'Move closer.',
    ProfilePhotoIssue.faceCutOff: 'Keep your whole face in the photo.',
    ProfilePhotoIssue.faceOffCenter: 'Centre your face.',
    ProfilePhotoIssue.faceTilted: 'Hold your head level.',
    ProfilePhotoIssue.faceTurned: 'Face the camera.',
    ProfilePhotoIssue.tooDark: 'Too dark. Add light.',
    ProfilePhotoIssue.tooBright: 'Too bright. Avoid direct light.',
    ProfilePhotoIssue.blurred: 'Blurred. Hold steady.',
    ProfilePhotoIssue.lowResolution: 'Use a larger photo.',
  };

  Future<void> _check(ImageSource source) async {
    setState(() => _busy = true);
    try {
      final picked = await ImagePicker().pickImage(source: source);
      if (picked == null) return;
      final file = File(picked.path);
      final type = _type;
      DocumentQualityResult? result;
      ProfilePhotoResult? profile;
      if (type == null) {
        profile = await _profileService.check(file);
      } else {
        result = await _service.detectDocumentQuality(file, documentType: type);
      }
      if (!mounted) return;
      setState(() {
        _image = file;
        _result = result;
        _profile = profile;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _service.dispose();
    _profileService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _result, p = _profile;
    return Scaffold(
      appBar: AppBar(title: const Text('Document quality')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<DocumentType?>(
            segments: [
              for (final t in DocumentType.values)
                ButtonSegment(value: t, label: Text(t.name)),
              const ButtonSegment(value: null, label: Text('profile')),
            ],
            selected: {_type},
            onSelectionChanged: _busy
                ? null
                : (s) => setState(() {
                    _type = s.first;
                    _image = null;
                    _result = null;
                    _profile = null;
                  }),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_image != null) Image.file(_image!, height: 260),
          if (_error != null) Text(_error!),
          if (r != null) ...[
            Text(r.quality.name, style: Theme.of(context).textTheme.titleLarge),
            Text(_advice[r.quality]!),
            for (final s in r.scores.entries)
              Text('${s.key.name}: ${(s.value * 100).toStringAsFixed(1)}%'),
          ],
          if (p != null) ...[
            Text(
              p.isSuitable ? 'Suitable' : 'Not suitable',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            for (final i in p.issues) Text(_profileAdvice[i]!),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : () => _check(ImageSource.camera),
            child: const Text('Take photo'),
          ),
          OutlinedButton(
            onPressed: _busy ? null : () => _check(ImageSource.gallery),
            child: const Text('Choose image'),
          ),
        ],
      ),
    );
  }
}
