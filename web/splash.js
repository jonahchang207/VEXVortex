// Fade the loading splash out once Flutter has painted its first frame.
// (An external file rather than an inline script, so the site's CSP needs
// no 'unsafe-inline' for scripts.)
window.addEventListener('flutter-first-frame', function () {
  var splash = document.getElementById('splash');
  if (!splash) return;
  splash.style.opacity = '0';
  setTimeout(function () { splash.remove(); }, 300);
});
