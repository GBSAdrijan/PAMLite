/*
 * pamlite v8 – Zusatzfunktionen für die Guacamole-Oberfläche
 *  - eigenes Favicon und Seitentitel
 *  - Erkennung laufender Sitzungen (blendet den Kopfbereich aus)
 *  - Erkennung von Verbindungsgruppen für das Layout
 */
(function () {
    'use strict';

    var BASE = 'app/ext/pamlite-branding/images/';
    window.PAMLITE_VERSION = 'pamlite-v8';

    function setFavicon() {
        var head = document.head || document.getElementsByTagName('head')[0];
        if (!head) return;
        var links = head.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]');
        if (!links.length) {
            var l = document.createElement('link');
            l.rel = 'icon';
            head.appendChild(l);
            links = [l];
        }
        for (var i = 0; i < links.length; i++) {
            var link = links[i];
            var big = link.rel === 'apple-touch-icon' || /144|192/.test(link.getAttribute('sizes') || '');
            var want = BASE + (big ? 'favicon-192.png' : 'favicon.png');
            if (link.getAttribute('href') !== want) {
                link.setAttribute('href', want);
                link.setAttribute('type', 'image/png');
            }
        }
        if (/apache guacamole/i.test(document.title)) document.title = 'pamlite';
    }

    function markClient() {
        if (!document.body) return;
        var inClient = location.hash.indexOf('#/client/') === 0;
        if (document.body.classList.contains('pl-client') !== inClient)
            document.body.classList.toggle('pl-client', inClient);
    }

    function markGroups() {
        var items = document.querySelectorAll('.all-connections .list-item');
        for (var i = 0; i < items.length; i++) {
            var isGroup = !!items[i].querySelector('.list-item, .children');
            if (items[i].classList.contains('pl-group') !== isGroup)
                items[i].classList.toggle('pl-group', isGroup);
        }
    }

    var scheduled = false;
    function run() {
        scheduled = false;
        try { setFavicon(); } catch (e) { /* ignorieren */ }
        try { markClient(); } catch (e) { /* ignorieren */ }
        try { markGroups(); } catch (e) { /* ignorieren */ }
    }
    function schedule() {
        if (scheduled) return;
        scheduled = true;
        setTimeout(run, 60);
    }

    function start() {
        run();
        try {
            new MutationObserver(schedule).observe(document.documentElement,
                { childList: true, subtree: true });
        } catch (e) {
            setInterval(run, 1500);
        }
        window.addEventListener('hashchange', schedule);
    }

    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
    else start();
})();
