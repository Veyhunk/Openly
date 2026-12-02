'use strict';

(() => {
  const original = window.open;
  let trustedClick;
  document.addEventListener('click', event => {
    if (!event.isTrusted || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    trustedClick = event;
    setTimeout(() => { if (trustedClick === event) trustedClick = undefined; }, 0);
  }, true);
  window.open = function (address, target, features) {
    // Preserve calls that may depend on the returned WindowProxy.
    if (trustedClick && navigator.userActivation?.isActive && typeof address === 'string' &&
        String(target).toLowerCase() === '_blank' &&
        /(?:^|,)\s*(?:noopener|noreferrer)(?:=(?:1|yes|true))?\s*(?:,|$)/i.test(features ?? '')) {
      const request = new CustomEvent('openly-open-link', {
        cancelable: true,
        detail: JSON.stringify({ address, x: trustedClick.clientX, y: trustedClick.clientY })
      });
      if (!document.dispatchEvent(request)) {
        trustedClick.preventDefault();
        return null;
      }
    }
    return Reflect.apply(original, this, arguments);
  };
})();
