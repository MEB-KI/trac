// Participant frontend configuration for the podman deployment.
// Mounted over frontend/src/js/config.js (see podman/README.md).
// Upstream template: dev_tools/docker/frontend_settings/config.dev-docker.js
// Imprint/privacy links are no longer set here: TUD_IMPRINT_URL / TUD_PRIVACY_URL in .env.
export const config = {
  // Same origin as the page; nginx in the web container proxies /tud_backend/.
  apiBaseUrl: '/tud_backend/api',

  // Locales ship inside the app (src/locales/).
  localesUrl: new URL('../locales/', import.meta.url).href,

  supportedLanguages: ['sv', 'en'],
  defaultLanguage: 'sv',

  // Imported legacy config with a second timeline: show only the resolved one.
  multiTimelinePolicy: 'ignore',

  studyName: null,
  participantId: null,
};
