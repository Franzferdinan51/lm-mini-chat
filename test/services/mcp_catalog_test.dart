import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/mcp_catalog.dart';

void main() {
  test('Hugging Face preset uses the official OAuth endpoint', () {
    final hf = mcpPresets.singleWhere((p) => p.id == 'huggingface');
    expect(hf.name, 'Hugging Face');
    expect(hf.url, 'https://huggingface.co/mcp?login');
    expect(hf.supportsOAuth, isTrue);
  });

  test('GitHub stays on token auth because it has no dynamic registration', () {
    final github = mcpPresets.singleWhere((p) => p.id == 'github');
    expect(github.supportsOAuth, isFalse);
  });

  test('OAuth-capable presets include the expected services', () {
    final oauth =
        mcpPresets.where((p) => p.supportsOAuth).map((p) => p.id).toSet();
    expect(
      oauth,
      containsAll([
        'notion',
        'linear',
        'atlassian',
        'figma',
        'supabase',
        'huggingface'
      ]),
    );
  });
}
