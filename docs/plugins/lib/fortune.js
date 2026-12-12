// Fortune uses a paywall wrapper for the continuation even when the response
// already contains the story. Keep editorial blocks in their original order
// and leave empty/prompt-only wrappers to the ordinary access checks.
const LunaFortune = (() => {
    function prepare(html, url) {
        const {hostname = '', pathname = ''} = luna.parseURL(url) || {};
        if (hostname !== 'fortune.com' && !hostname.endsWith('.fortune.com')) return html;
        if (!/^\/(?:article\/|\d{4}\/\d{2}\/\d{2}\/)[^/]+/.test(pathname)) return html;
        if (!html.includes('paywall')) return html;

        const doc = luna.html.parse(html, url);
        const continuation = doc.querySelector('.paywall.paywallActive');
        if (!continuation) return html;
        const paragraphs = continuation.querySelectorAll('p').filter(p =>
            !p.hasAttribute('hidden') && p.getAttribute('aria-hidden') !== 'true' &&
            p.textContent.trim().length >= 60);
        if (paragraphs.length < 2 || paragraphs.reduce((sum, p) => sum + p.textContent.length, 0) < 300) {
            const offersSubscription = /subscribe to (?:read|continue)|to continue reading/i
                .test(continuation.textContent);
            return offersSubscription || continuation.querySelector('#article-piano-template-plea-container')
                ? null : html;
        }

        // Keep semantic containers such as an article or articleBody while
        // clearing the publisher's rendering classes from the continuation.
        const tag = continuation.tagName.toLowerCase();
        const attributes = continuation.attributes;
        attributes.class = attributes.class.split(/\s+/)
            .filter(name => name !== 'paywall' && name !== 'paywallActive').join(' ');
        const opening = '<' + tag + Object.keys(attributes)
            .map(name => ' ' + name + '="' + LunaWeb.escape(attributes[name]) + '"').join('') + '>';
        const body = doc.body.innerHTML.replace(continuation.outerHTML,
            () => opening + continuation.innerHTML + '</' + tag + '>');
        return '<html><head>' + (doc.head ? doc.head.innerHTML : '') +
            '</head><body>' + body + '</body></html>';
    }

    return {prepare};
})();
