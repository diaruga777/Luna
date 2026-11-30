function isNYTGiftURL(url) {
    return !!url && /(^|\.)nytimes\.com\.?$/i.test(url.hostname)
        && !!url.searchParams.get("unlocked_article_code");
}

// Safari and the plugin's live browser share the same check. Read rendered
// paragraphs from NYT's story body so the share payload never includes scripts,
// hidden paragraphs, or the surrounding gift and subscription messages.
function visibleNYTGiftText(doc) {
    const walls = doc.querySelectorAll('#gateway-content, [data-testid="paywall"], [role="dialog"]');
    for (const wall of walls) {
        if (wall.getClientRects().length && /subscribe to (continue|read)|sign in to (continue|read)|gift (?:article|link) (?:has )?expired/i.test(wall.innerText)) {
            return null;
        }
    }

    const paragraphs = doc.querySelectorAll(
        'article section[name="articleBody"] p, article [data-testid="article-body"] p, article [itemprop="articleBody"] p');
    const text = Array.from(paragraphs, paragraph =>
        paragraph.getClientRects().length
            && doc.defaultView.getComputedStyle(paragraph).visibility === "visible"
            && !paragraph.closest('[hidden], [aria-hidden="true"]')
            ? paragraph.innerText.trim() : ""
    ).filter(Boolean).join("\n\n");
    return text.length >= 1200 ? text : null;
}
