/// Curated Hermes Marketplace picks that work as LM Mini Chat plugins.
///
/// Each entry points at a portable Agent Plugins v1 package pinned to a
/// reviewed commit in the Hermes plugin catalog. Only streamable-HTTP
/// connectors are listed here because the app's MCP client speaks HTTP,
/// not stdio. Installs fetch `plugin.json`, `mcp.json`, and the listed
/// `SKILL.md` files from that exact commit.
class HermesMarketPlugin {
  const HermesMarketPlugin({
    required this.id,
    required this.title,
    required this.description,
    required this.repo,
    required this.sha,
    this.subdir = '',
    required this.version,
    required this.maintainer,
    required this.tier,
    required this.category,
    this.skillPaths = const [],
    this.docsUrl,
  });

  final String id;
  final String title;
  final String description;

  /// GitHub `owner/repo`.
  final String repo;
  final String sha;
  final String subdir;
  final String version;
  final String maintainer;
  final String tier;
  final String category;
  final List<String> skillPaths;
  final String? docsUrl;

  String get sourceUrl =>
      'https://github.com/$repo/tree/$sha'
      '${subdir.isEmpty ? '' : '/$subdir'}';

  String rawUrl(String relativePath) {
    final prefix = subdir.isEmpty ? '' : '$subdir/';
    return 'https://raw.githubusercontent.com/$repo/$sha/$prefix$relativePath';
  }
}

const String hermesMarketUrl = 'https://hermesagent.com/marketplace';

/// A small, real snapshot of Hermes Marketplace entries. Descriptions and
/// versions mirror the pinned plugin packages; the listing itself is
/// attributed to the Hermes plugin catalog.
const List<HermesMarketPlugin> hermesMarketPlugins = [
  HermesMarketPlugin(
    id: 'github-locker',
    title: 'GitHub.Locker',
    description:
        'Find open-source GitHub projects by task, see trending repos and '
        'read plain-language summaries from the GitHub.Locker catalog. '
        'Read-only, no sign-in.',
    repo: 'zer0person/github-locker-mcp',
    sha: 'cfdbe54c9760b85c3eb1253a80f33ceb5d574baf',
    version: '1.0.0',
    maintainer: 'GitHub.Locker',
    tier: 'community',
    category: 'web',
    skillPaths: ['skills/github-locker/SKILL.md'],
  ),
  HermesMarketPlugin(
    id: 'parallel-search',
    title: 'Parallel Search',
    description:
        'Free web search and page fetching through Parallel\'s hosted MCP. '
        'No account or API key required.',
    repo: 'parallel-web/search-mcp',
    sha: '872e6c95da3a668dd44081da3ec587daeacf7270',
    version: '0.1.3',
    maintainer: 'georgeatparallel',
    tier: 'community',
    category: 'web',
    skillPaths: ['skills/parallel-search-setup/SKILL.md'],
    docsUrl: 'https://docs.parallel.ai/integrations/mcp/quickstart',
  ),
  HermesMarketPlugin(
    id: 'searchscope-ai-visibility',
    title: 'Search Scope AI Visibility',
    description:
        'Audit any public website for AI search visibility: entity clarity, '
        'AI retrievability, trust signals, structured data and prompts to '
        'monitor. Free and read-only.',
    repo: 'InovArcAi/searchscope-ai-visibility-mcp',
    sha: 'c32b657bbf6a2f28ad694acbfd3907395de95237',
    version: '1.0.0',
    maintainer: 'Search Scope',
    tier: 'community',
    category: 'tools',
    skillPaths: ['skills/ai-visibility-audit/SKILL.md'],
    docsUrl: 'https://mcp.searchscope.com.au/',
  ),
  HermesMarketPlugin(
    id: 'zapier',
    title: 'Zapier',
    description:
        'Automate workflows across 10,000+ apps. Run one-off actions or '
        'build automations with triggers through Zapier MCP. OAuth sign-in.',
    repo: 'zapier/mcp',
    sha: 'd42ab6bdab59320619ca3c830a74365c35017f28',
    subdir: 'plugins/hermes',
    version: '1.0.0',
    maintainer: 'Zapier',
    tier: 'community',
    category: 'automation',
    docsUrl: 'https://docs.zapier.com/mcp/home',
  ),
];
