import { defineConfig } from 'vitepress'
import fs from 'node:fs'
import path from 'node:path'

// The site reuses the repository's own Markdown: PRIVACY.md, SECURITY.md, CHANGELOG.md and docs/*.md are copied into
// this folder when the config loads (the copies are git-ignored), so they are edited in one place only. The home,
// getting-started and support pages are written here.
const repo = 'https://github.com/aurimasniekis/swift-pulse-ios-exporter'
const base = '/swift-pulse-ios-exporter/'
const site = path.resolve(__dirname, '..')
const root = path.resolve(site, '..')

// Source file (relative to the repo root) → page path on the site (relative to this folder).
const pages: Record<string, string> = {
  'website/index.md': 'index.md',
  'website/getting-started.md': 'getting-started.md',
  'website/support.md': 'support.md',
  'PRIVACY.md': 'privacy.md',
  'SECURITY.md': 'security.md',
  'CHANGELOG.md': 'changelog.md',
  'docs/ARCHITECTURE.md': 'docs/architecture.md',
  'docs/EVENT_SCHEMA.md': 'docs/event-schema.md',
  'docs/PULSE_INTEGRATION.md': 'docs/pulse-integration.md',
  'docs/BACKGROUND_AND_CAPABILITIES.md': 'docs/background.md',
  'docs/GEOCODING.md': 'docs/geocoding.md',
  'docs/HEALTH_DATA.md': 'docs/health-data.md',
  'docs/PULSE_STATES_TERRAFORM.md': 'docs/pulse-states-terraform.md',
  'docs/DECISIONS.md': 'docs/decisions.md',
  'docs/DEVICE_TEST_PLAN.md': 'docs/device-test-plan.md',
}
const sourceOf = Object.fromEntries(Object.entries(pages).map(([source, page]) => [page, source]))

// Copy the repository's pages and images in. Runs on every config load, so `vitepress dev` and CI always see the
// current files.
for (const [source, page] of Object.entries(pages)) {
  if (source.startsWith('website/')) continue
  fs.mkdirSync(path.dirname(path.join(site, page)), { recursive: true })
  fs.copyFileSync(path.join(root, source), path.join(site, page))
}
fs.rmSync(path.join(site, 'public'), { recursive: true, force: true })
fs.cpSync(path.join(root, 'docs/images'), path.join(site, 'public/images'), { recursive: true })
fs.copyFileSync(path.join(root, 'docs/images/icon.png'), path.join(site, 'public/icon.png'))

/** Relative links are resolved against the page's original location in the repository. Links to other pages become
 *  site links; links to anything else (source code, LICENSE, README…) point to the file on GitHub, so nothing on the
 *  site is a dead link. */
function repoLinks(md: any) {
  const rewrite = (href: string | null, page: string): string | null => {
    if (!href || /^[a-z][a-z0-9+.-]*:/i.test(href) || href.startsWith('#') || href.startsWith('/')) return href
    const source = sourceOf[page]
    if (!source) return href
    const [target, hash] = href.split('#')
    const resolved = path.posix.normalize(path.posix.join(path.posix.dirname(source), target))
    const anchor = hash ? '#' + hash : ''
    const sitePage = pages[resolved]
    if (sitePage) return '/' + sitePage.replace(/(index)?\.md$/, '') + anchor
    const kind = target.endsWith('/') ? 'tree' : 'blob'
    return `${repo}/${kind}/main/${resolved.replace(/\/$/, '')}${anchor}`
  }
  md.core.ruler.push('repo_links', (state: any) => {
    const page: string = state.env.relativePath ?? ''
    for (const token of state.tokens) {
      for (const child of token.children ?? []) {
        if (child.type === 'link_open') child.attrSet('href', rewrite(child.attrGet('href'), page))
      }
    }
  })
}

export default defineConfig({
  title: 'Pulse Exporter',
  description: "Your iPhone's location, motion, health and device telemetry, delivered to your own server.",
  lang: 'en-US',
  base,
  cleanUrls: true,
  lastUpdated: false,
  sitemap: { hostname: `https://aurimasniekis.github.io${base}` },
  head: [
    ['link', { rel: 'icon', type: 'image/png', href: `${base}icon.png` }],
    ['meta', { name: 'theme-color', content: '#216dc6' }],
  ],
  // "Edit this page" opens the original file in the repository, not the copy.
  transformPageData(pageData) {
    pageData.filePath = sourceOf[pageData.relativePath] ?? `website/${pageData.relativePath}`
  },
  markdown: {
    config: (md) => md.use(repoLinks),
  },
  themeConfig: {
    logo: '/icon.png',
    nav: [
      { text: 'Get started', link: '/getting-started' },
      { text: 'Docs', link: '/docs/architecture' },
      { text: 'Privacy', link: '/privacy' },
      { text: 'Support', link: '/support' },
      { text: 'Changelog', link: '/changelog' },
    ],
    sidebar: [
      {
        text: 'Using the app',
        items: [
          { text: 'Get started', link: '/getting-started' },
          { text: 'Background behaviour', link: '/docs/background' },
          { text: 'Apple Health data', link: '/docs/health-data' },
          { text: 'Places and geocoding', link: '/docs/geocoding' },
        ],
      },
      {
        text: 'Integrating',
        items: [
          { text: 'Pulse integration', link: '/docs/pulse-integration' },
          { text: 'Event schema', link: '/docs/event-schema' },
          { text: 'Pulse states with Terraform', link: '/docs/pulse-states-terraform' },
        ],
      },
      {
        text: 'Inside the app',
        items: [
          { text: 'Architecture', link: '/docs/architecture' },
          { text: 'Design decisions', link: '/docs/decisions' },
          { text: 'Device test plan', link: '/docs/device-test-plan' },
        ],
      },
      {
        text: 'About',
        items: [
          { text: 'Privacy policy', link: '/privacy' },
          { text: 'Support', link: '/support' },
          { text: 'Security', link: '/security' },
          { text: 'Changelog', link: '/changelog' },
        ],
      },
    ],
    socialLinks: [{ icon: 'github', link: repo }],
    search: { provider: 'local' },
    editLink: { pattern: `${repo}/edit/main/:path`, text: 'Edit this page on GitHub' },
    footer: {
      message: 'Released under the Apache 2.0 license. Not affiliated with Apple.',
      copyright: '© 2026 Aurimas Niekis',
    },
  },
})
