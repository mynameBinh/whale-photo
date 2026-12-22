import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

/// Chọn ảnh từ thư viện (điện thoại) hoặc hộp thoại tệp (máy tính).
Future<List<String>> pickPhotoPaths() async {
  if (Platform.isIOS || Platform.isAndroid) {
    // imageQuality 100 = giữ nguyên độ nét, và đổi ảnh HEIC của iPhone sang JPEG.
    final xs = await ImagePicker().pickMultiImage(imageQuality: 100, requestFullMetadata: false);
    return [for (final x in xs) x.path];
  }
  final r = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.image, allowCompression: false);
  return [for (final f in r?.files ?? <PlatformFile>[]) if (f.path != null) f.path!];
}
