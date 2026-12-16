import { defineConfig } from 'vitepress'

// Product canonical path is /docs/. Override for GitHub Pages via DOCS_BASE.
const base = process.env.DOCS_BASE || '/docs/'

// Optional build-time origin (e.g. https://staging.insights.example.com).
// When unset, the theme rewrites App links to window.location.origin at runtime
// so the same image works on staging and production.
const appOrigin = (process.env.FRONTEND_URL || '').replace(/\/$/, '')
const appHome = appOrigin || 'https://insights.example.com'

export default defineConfig({
  title: 'Aixle Insights',
  description: 'AI tool analytics for engineering teams',
  base,
  ignoreDeadLinks: 'localhostLinks',
  cleanUrls: true,

  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: `${base}favicon.svg` }],
  ],

  themeConfig: {
    // logo: '/logo.svg',  // uncomment and add website/public/logo.svg before launch

    nav: [
      { text: 'Quickstart', link: '/quickstart' },
      { text: 'Guide', link: '/guide/connectors' },
      { text: 'Reference', link: '/reference/architecture' },
      { text: 'App', link: appHome },
      { text: 'GitHub', link: 'https://github.com/AixleHQ/insights' },
    ],

    sidebar: [
      {
        text: 'Getting Started',
        items: [
          { text: 'Quickstart', link: '/quickstart' },
        ],
      },
      {
        text: 'User Guide',
        items: [
          { text: 'Connecting Tools', link: '/guide/connectors' },
          { text: 'Configuration', link: '/guide/configuration' },
          { text: 'Contributing', link: '/guide/contributing' },
        ],
      },
      {
        text: 'Reference',
        items: [
          { text: 'Architecture', link: '/reference/architecture' },
          { text: 'CLI / MCP Server', link: '/reference/cli' },
        ],
      },
    ],

    // No socialLinks — product docs match Flow (no GitHub icon in the top-right).
    // Repo link stays in nav as a text item.

    search: {
      provider: 'local',
    },

    footer: {
      // Product docs are built from this repository.
      message: 'Open-source docs · https://github.com/AixleHQ/insights',
      copyright: '© 2026 Dualboot Partners, LLC',
    },
  },
})
