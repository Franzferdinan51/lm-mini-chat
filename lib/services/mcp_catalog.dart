/// One-tap catalog entry for a hosted MCP connector. Most hosted services
/// use OAuth; paste an access token/API key in the connect sheet if the
/// service requires one.
class McpPreset {
  const McpPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.url,
    required this.category,
    required this.icon,
    this.tokenHint =
        'Access token (optional if this endpoint allows anonymous use)',
  });

  final String id;
  final String name;
  final String description;
  final String url;
  final String category;
  final String icon;
  final String tokenHint;

  /// Whether the service supports MCP dynamic client registration, so a
  /// one-tap browser OAuth flow works without pre-registering an app.
  bool get supportsOAuth => const {
        'notion',
        'linear',
        'atlassian',
        'figma',
        'supabase',
        'huggingface',
      }.contains(id);
}

const List<McpPreset> mcpPresets = [
  McpPreset(
    id: 'github',
    name: 'GitHub',
    description: 'Repos, issues, PRs, workflows and code search.',
    url: 'https://api.githubcopilot.com/mcp/',
    category: 'Developer',
    icon: 'code',
    tokenHint: 'GitHub personal access token or OAuth token',
  ),
  McpPreset(
    id: 'huggingface',
    name: 'Hugging Face',
    description: 'Models, datasets, Spaces, papers, jobs and Hub search.',
    url: 'https://huggingface.co/mcp?login',
    category: 'AI',
    icon: 'model_training',
    tokenHint: 'Hugging Face access token (or use browser OAuth)',
  ),
  McpPreset(
    id: 'notion',
    name: 'Notion',
    description: 'Search, read and edit pages and databases.',
    url: 'https://mcp.notion.com/mcp',
    category: 'Productivity',
    icon: 'notes',
    tokenHint: 'Notion integration token or OAuth token',
  ),
  McpPreset(
    id: 'linear',
    name: 'Linear',
    description: 'Issues, projects, cycles and team planning.',
    url: 'https://mcp.linear.app/mcp',
    category: 'Productivity',
    icon: 'task',
    tokenHint: 'Linear API key or OAuth token',
  ),
  McpPreset(
    id: 'slack',
    name: 'Slack',
    description: 'Search channels, read threads and send messages.',
    url: 'https://mcp.slack.com/mcp',
    category: 'Communication',
    icon: 'chat',
    tokenHint: 'Slack OAuth token',
  ),
  McpPreset(
    id: 'gmail',
    name: 'Gmail',
    description: 'Search and read Gmail through Google Workspace.',
    url: 'https://gmailmcp.googleapis.com/mcp/v1',
    category: 'Google',
    icon: 'mail',
    tokenHint: 'Google OAuth access token',
  ),
  McpPreset(
    id: 'atlassian',
    name: 'Jira & Confluence',
    description: 'Jira issues, Confluence pages and team work.',
    url: 'https://mcp.atlassian.com/v2/mcp',
    category: 'Productivity',
    icon: 'view_kanban',
    tokenHint: 'Atlassian API token or OAuth token',
  ),
  McpPreset(
    id: 'figma',
    name: 'Figma',
    description: 'Design files, components, comments and FigJam.',
    url: 'https://mcp.figma.com/mcp',
    category: 'Design',
    icon: 'brush',
    tokenHint: 'Figma access token',
  ),
  McpPreset(
    id: 'stripe',
    name: 'Stripe',
    description: 'Customers, payments, invoices and subscriptions.',
    url: 'https://mcp.stripe.com',
    category: 'Finance',
    icon: 'payments',
    tokenHint: 'Stripe restricted API key',
  ),
  McpPreset(
    id: 'sentry',
    name: 'Sentry',
    description: 'Errors, issues, performance and releases.',
    url: 'https://mcp.sentry.dev/mcp',
    category: 'Developer',
    icon: 'bug_report',
    tokenHint: 'Sentry OAuth token',
  ),
  McpPreset(
    id: 'supabase',
    name: 'Supabase',
    description: 'Postgres, auth, storage and project ops.',
    url: 'https://mcp.supabase.com/mcp',
    category: 'Developer',
    icon: 'storage',
    tokenHint: 'Supabase access token',
  ),
  McpPreset(
    id: 'hubspot',
    name: 'HubSpot',
    description: 'CRM contacts, deals, pipelines and tickets.',
    url: 'https://mcp.hubspot.com',
    category: 'CRM',
    icon: 'handshake',
    tokenHint: 'HubSpot access token',
  ),
  McpPreset(
    id: 'asana',
    name: 'Asana',
    description: 'Projects, tasks and team timelines.',
    url: 'https://mcp.asana.com/v2/mcp',
    category: 'Productivity',
    icon: 'checklist',
    tokenHint: 'Asana access token',
  ),
  McpPreset(
    id: 'canva',
    name: 'Canva',
    description: 'Designs, templates and brand assets.',
    url: 'https://api.canva.com/connect/v1/mcp',
    category: 'Design',
    icon: 'palette',
    tokenHint: 'Canva access token',
  ),
  McpPreset(
    id: 'box',
    name: 'Box',
    description: 'Search and work with files in Box.',
    url: 'https://mcp.box.com',
    category: 'Storage',
    icon: 'folder',
    tokenHint: 'Box access token',
  ),
];
