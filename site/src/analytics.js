// Analytics is opt-in; no Google request is made before acceptance.
(function () {
  'use strict';
  if (!['psfdx.com', 'www.psfdx.com'].includes(location.hostname)) return;
  const id = 'G-TDCHL13HSV';
  const key = 'psfdx-analytics-consent';
  let choice = null;
  try { choice = localStorage.getItem(key); } catch (_) {}
  const panel = document.createElement('section');
  panel.className = 'analytics-panel';
  panel.setAttribute('aria-label', 'Analytics privacy preferences');
  const note = document.createElement('p');
  note.textContent = 'Optional Google Analytics cookies help us understand website visits and installation interest. Google receives usage and device information. No advertising tracking is enabled. You can change your choice at any time.';
  panel.append(note);
  function button(label, action) {
    const b = document.createElement('button');
    b.type = 'button'; b.textContent = label; b.addEventListener('click', action);
    return b;
  }
  let active = false;
  function start() {
    if (active) return;
    active = true;
    window['ga-disable-' + id] = false;
    window.dataLayer = window.dataLayer || [];
    window.gtag = function () { window.dataLayer.push(arguments); };
    window.gtag('consent', 'default', {analytics_storage:'granted', ad_storage:'denied', ad_user_data:'denied', ad_personalization:'denied'});
    window.gtag('js', new Date());
    window.gtag('config', id, {allow_google_signals:false, allow_ad_personalization_signals:false, page_location:location.origin + location.pathname});
    const tag = document.createElement('script');
    tag.async = true;
    tag.src = 'https://www.googletagmanager.com/gtag/js?id=' + id;
    document.head.append(tag);
  }
  function save(value) {
    choice = value;
    try { localStorage.setItem(key, value); } catch (_) {}
    panel.hidden = true;
    if (value === 'yes') {
      if (active && window['ga-disable-' + id]) location.reload();
      else start();
    } else {
      window['ga-disable-' + id] = true;
      if (active) {
        for (const cookie of document.cookie.split(';')) {
          const name = cookie.split('=')[0].trim();
          if (/^_ga(?:_|$)/.test(name)) {
            for (const domain of ['', '; domain=' + location.hostname, '; domain=.psfdx.com']) {
              document.cookie = name + '=; Max-Age=0; path=/' + domain;
            }
          }
        }
        location.reload();
      }
    }
  }
  panel.append(button('Accept analytics', () => save('yes')), button('Reject analytics', () => save('no')));
  const settings = button('Analytics preferences', () => { panel.hidden = !panel.hidden; });
  settings.className = 'analytics-settings';
  (document.querySelector('footer') || document.body).append(settings);
  document.body.append(panel);
  panel.hidden = choice === 'yes' || choice === 'no';
  if (choice === 'yes') start();
  function track(event) {
    if (choice === 'yes' && active && window.gtag) window.gtag('event', event);
  }
  document.addEventListener('psfdx-copy-success', e => {
    const command = e.detail;
    if (/npx skills add/i.test(command)) track('ai_skill_install_copy');
    else if (/Install-Module\s+psfdx\b/i.test(command)) track('powershell_install_copy');
  });
  document.addEventListener('click', e => {
    const a = e.target.closest('a[href]');
    if (a && a.pathname === '/reference/psfdx-full.md') track('markdown_reference_download');
  });
})();
