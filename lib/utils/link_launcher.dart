import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens an external link in the system browser (or the default mail app for
/// `mailto:`). Returns true when launch was requested.
Future<bool> openExternalLink(BuildContext context, String? rawHref) async {
  final href = (rawHref ?? '').trim();
  if (href.isEmpty) return false;
  var uri = Uri.tryParse(href);
  if (uri == null) return false;
  if (!uri.hasScheme) {
    uri = Uri.tryParse('https://$href');
  }
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https' && scheme != 'mailto') {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot open this link: $href')),
      );
    }
    return false;
  }
  try {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $href')),
      );
    }
    return launched;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $href')),
      );
    }
    return false;
  }
}
