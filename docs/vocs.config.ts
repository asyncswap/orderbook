import { defineConfig } from 'vocs/config'
// Written by scripts/sync.mjs from `forge doc`; not committed.
import { sidebar as referenceSidebar } from './src/generated/reference-sidebar.ts'

export default defineConfig({
  title: 'Async Swap',
  description:
    'Limit orders that wait as Uniswap v4 liquidity and earn LP fees as they fill.',
  // vocs emits <base href={baseUrl}>, so it is set only for the published build (the docs workflow);
  // left unset, local `dev`/`preview` load everything from localhost.
  baseUrl: process.env.DOCS_BASE_URL,
  // Static HTML for every page, so the site is served from GitHub Pages.
  renderStrategy: 'full-static',
  // Brand kit: octagonal mark + wordmark lockup, monochrome palette (Carbon #111111 / Paper #F2F2F2).
  iconUrl: '/favicon.ico',
  logoUrl: { light: '/logo-light.svg', dark: '/logo-dark.svg' },
  accentColor: 'light-dark(#111111, #F2F2F2)',
  ogImageUrl: `${process.env.DOCS_BASE_URL ?? ''}/brand/og.png`,
  head: {
    link: [
      { rel: 'icon', type: 'image/png', sizes: '32x32', href: '/brand/icon-32.png' },
      { rel: 'apple-touch-icon', href: '/brand/apple-touch-icon.png' },
    ],
  },
  topNav: [
    { text: 'Guides', link: '/trade' },
    { text: 'How it works', link: '/protocol' },
    { text: 'Contracts', link: '/reference' },
    { text: 'Deployments', link: '/deployments' },
    { text: 'App', link: 'https://app.asyncswap.org' },
  ],
  socials: [{ icon: 'github', link: 'https://github.com/asyncswap/orderbook' }],
  sidebar: [
    { text: 'Introduction', link: '/' },
    {
      text: 'Guides',
      items: [
        { text: 'Trade', link: '/trade' },
        { text: 'Integrate', link: '/integrate' },
        { text: 'Run the scripts', link: '/scripts' },
      ],
    },
    { text: 'How it works', link: '/protocol' },
    { text: 'Compared with other hooks', link: '/comparison' },
    { text: 'Deployments', link: '/deployments' },
    { text: 'Governance', link: 'https://github.com/asyncswap/contracts/blob/main/content/governance.md' },
    {
      text: 'Security',
      items: [
        { text: 'Overview', link: '/security' },
        { text: 'Audit scope', link: '/audit/scope' },
        { text: 'Whitehat Safe Harbor', link: '/security/safe-harbor' },
      ],
    },
    {
      text: 'Contract reference',
      collapsed: true,
      items: [{ text: 'Overview', link: '/reference' }, ...referenceSidebar],
    },
  ],
})
