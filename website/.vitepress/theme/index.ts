import DefaultTheme from 'vitepress/theme'
import type { Theme } from 'vitepress'
import './custom.css'

const APP_LINK_LABELS = new Set(['App', 'Open Insights'])

function rewriteAppLinksToCurrentOrigin() {
  if (typeof window === 'undefined') return
  // Only when docs are served under the product host (/docs/...), not GitHub Pages.
  if (!window.location.pathname.startsWith('/docs')) return

  const home = `${window.location.origin}/`
  document.querySelectorAll<HTMLAnchorElement>('a').forEach((a) => {
    const label = (a.textContent || '').trim()
    if (APP_LINK_LABELS.has(label) || label.startsWith('Open Insights')) {
      a.href = home
    }
  })
}

const theme: Theme = {
  extends: DefaultTheme,
  enhanceApp({ router }) {
    if (typeof window === 'undefined') return
    rewriteAppLinksToCurrentOrigin()
    router.onAfterRouteChange = () => {
      rewriteAppLinksToCurrentOrigin()
    }
  },
}

export default theme
