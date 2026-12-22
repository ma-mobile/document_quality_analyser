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
  var _type = DocumentType.identity;
  File? _image;
  DocumentQualityResult? _result;
  String? _error;
  bool _busy = false;

  static const _advice = {
    DocumentQuality.CLEAR: 'Looks good.',
    DocumentQuality.BLURRED: 'Blurred. Hold steady and tap to focus.',
    DocumentQuality.PARTIALLY_BLURRED: 'Part of the document is unclear.',
    DocumentQuality.UNREADABLE: 'Unreadable. Move closer and add light.',
    DocumentQuality.NOT_DOCUMENT: 'This is not the expected document.',
  };

  Future<void> _check(ImageSource source) async {
    setState(() => _busy = true);
    try {
      final picked = await ImagePicker().pickImage(source: source);
      if (picked == null) return;
      final file = File(picked.path);
      final result = await _service.detectDocumentQuality(
        file,
        documentType: _type,
      );
      if (!mounted) return;
      setState(() {
        _image = file;
        _result = result;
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('Document quality')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<DocumentType>(
            segments: [
              for (final t in DocumentType.values)
                ButtonSegment(value: t, label: Text(t.name)),
            ],
            selected: {_type},
            onSelectionChanged: _busy
                ? null
                : (s) => setState(() {
                    _type = s.first;
                    _image = null;
                    _result = null;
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
