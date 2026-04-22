const FEED_API_URL = "/api/guides-feed";
const ARTICLE_API_URL = "/api/guides-article";

const state = {
    articles: [],
    filteredArticles: [],
    searchTerm: "",
    activeSlug: null,
    articleCache: {},
    feedGeneratedAt: null,
    feedError: "",
    detailError: "",
    loadingFeed: true,
    loadingArticle: false
};

const elements = {
    guideList: document.getElementById("guide-list"),
    guidePanel: document.getElementById("guide-panel"),
    guideKicker: document.getElementById("guide-kicker"),
    guideTitle: document.getElementById("guide-title"),
    guideDescription: document.getElementById("guide-description"),
    guideHighlights: document.getElementById("guide-highlights"),
    guideSections: document.getElementById("guide-sections"),
    guideSearchInput: document.getElementById("guide-search-input"),
    guideCount: document.getElementById("guide-count"),
    emptyState: document.getElementById("empty-state"),
    guideStatTotal: document.getElementById("guide-stat-total"),
    guideStatUpdated: document.getElementById("guide-stat-updated")
};

function escapeHtml(value) {
    return String(value ?? "")
        .replaceAll("&", "&amp;")
        .replaceAll("<", "&lt;")
        .replaceAll(">", "&gt;")
        .replaceAll('"', "&quot;")
        .replaceAll("'", "&#39;");
}

function formatDate(value) {
    if (!value) {
        return "Unknown";
    }

    const date = new Date(value);
    if (Number.isNaN(date.getTime())) {
        return value;
    }

    return new Intl.DateTimeFormat(undefined, {
        year: "numeric",
        month: "short",
        day: "numeric"
    }).format(date);
}

function guideCategory(title) {
    const normalized = String(title || "").toLowerCase();

    if (normalized.includes("tier list")) {
        return "Tier List";
    }

    if (normalized.includes("codes")) {
        return "Codes";
    }

    if (normalized.includes("update") || normalized.includes("countdown")) {
        return "Updates";
    }

    if (normalized.includes("how to get") || normalized.includes("how to farm")) {
        return "Farming";
    }

    if (normalized.includes("guide") || normalized.includes("wiki") || normalized.includes("quest") || normalized.includes("progression")) {
        return "Guide";
    }

    return "Article";
}

function articlePriorityScore(article) {
    const normalized = String(article?.title || "").toLowerCase();

    if (normalized.includes("tier list")) {
        return 0;
    }

    if (
        normalized.includes("item list") ||
        normalized.includes("items guide") ||
        normalized.includes("items") ||
        normalized.includes("devil fruits") ||
        normalized.includes("accessories") ||
        normalized.includes("runes")
    ) {
        return 1;
    }

    if (normalized.includes("wiki") || normalized.includes("map")) {
        return 2;
    }

    if (normalized.includes("codes") || normalized.includes("progression") || normalized.includes("guide")) {
        return 3;
    }

    if (normalized.includes("update") || normalized.includes("countdown")) {
        return 4;
    }

    return 5;
}

function articleTimestamp(article) {
    const rawValue = article?.modified_at || article?.published_at || "";
    const value = new Date(rawValue).getTime();
    return Number.isNaN(value) ? 0 : value;
}

function sortArticles(articles) {
    return [...articles].sort((left, right) => {
        const priorityDelta = articlePriorityScore(left) - articlePriorityScore(right);
        if (priorityDelta !== 0) {
            return priorityDelta;
        }

        return articleTimestamp(right) - articleTimestamp(left);
    });
}

function articleSearchText(article) {
    return [
        article.title,
        article.slug,
        guideCategory(article.title),
        article.description
    ].filter(Boolean).join(" ").toLowerCase();
}

function articleSummary(article) {
    if (article.description) {
        return article.description;
    }

    const publishedAt = article.modified_at || article.published_at;
    return `Updated ${formatDate(publishedAt)}.`;
}

function setGuideCountLabel() {
    if (state.feedError) {
        elements.guideCount.textContent = "Unable to load guides right now";
        return;
    }

    if (!state.articles.length) {
        elements.guideCount.textContent = "No guides available";
        return;
    }

    if (!state.searchTerm) {
        elements.guideCount.textContent = `Showing all ${state.filteredArticles.length} guides`;
        return;
    }

    elements.guideCount.textContent = `Showing ${state.filteredArticles.length} matching guides`;
}

function setStatCards() {
    if (elements.guideStatTotal) {
        elements.guideStatTotal.textContent = state.loadingFeed
            ? "Loading guides..."
            : `${state.articles.length} Sailor Piece guides`;
    }

    if (elements.guideStatUpdated) {
        const latestTimestamp = state.articles.reduce((highest, article) => Math.max(highest, articleTimestamp(article)), 0);
        const latestDate = latestTimestamp ? new Date(latestTimestamp).toISOString() : "";
        elements.guideStatUpdated.textContent = latestDate
            ? `Latest guide: ${formatDate(latestDate)}`
            : (state.feedGeneratedAt ? `Synced ${formatDate(state.feedGeneratedAt)}` : "Checking source...");
    }
}

function renderGuideList() {
    elements.guideList.innerHTML = "";

    if (state.feedError) {
        elements.emptyState.hidden = false;
        elements.emptyState.textContent = state.feedError;
        setGuideCountLabel();
        return;
    }

    if (!state.filteredArticles.length) {
        elements.emptyState.hidden = false;
        elements.emptyState.textContent = "No Sailor Piece guide matches that search.";
        setGuideCountLabel();
        return;
    }

    elements.emptyState.hidden = true;

    state.filteredArticles.forEach((article, index) => {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "guide-button";
        button.setAttribute("role", "tab");
        button.setAttribute("aria-selected", article.slug === state.activeSlug ? "true" : "false");
        button.dataset.slug = article.slug;

        if (article.slug === state.activeSlug) {
            button.classList.add("is-active");
        }

        button.innerHTML = `
            <div class="guide-button-top">
                <span>${escapeHtml(guideCategory(article.title))}</span>
                <span>${escapeHtml(formatDate(article.published_at))}</span>
            </div>
            <strong>${escapeHtml(article.title)}</strong>
            <p>${escapeHtml(articleSummary(article))}</p>
        `;

        button.addEventListener("click", () => {
            if (article.slug !== state.activeSlug) {
                state.activeSlug = article.slug;
                renderGuideList();
                renderLoadingPanel(article);
                void loadArticle(article.slug);
            }
        });

        if (index === 0 && !state.activeSlug) {
            state.activeSlug = article.slug;
            button.classList.add("is-active");
            button.setAttribute("aria-selected", "true");
        }

        elements.guideList.appendChild(button);
    });

    setGuideCountLabel();
}

function renderLoadingPanel(article) {
    elements.guideKicker.textContent = guideCategory(article.title);
    elements.guideTitle.textContent = article.title;
    elements.guideDescription.textContent = "Loading the latest guide details...";

    elements.guideHighlights.innerHTML = `
        <article class="highlight-card">
            <span>Category</span>
            <strong>${escapeHtml(guideCategory(article.title))}</strong>
        </article>
        <article class="highlight-card">
            <span>Published</span>
            <strong>${escapeHtml(formatDate(article.published_at))}</strong>
        </article>
        <article class="highlight-card">
            <span>Status</span>
            <strong>Loading article</strong>
        </article>
    `;

    elements.guideSections.innerHTML = `
        <article class="section-card">
            <h3>Loading guide</h3>
            <div class="section-body">
                <p class="section-paragraph">Fetching the latest Sailor Piece guide sections and FAQ details.</p>
            </div>
        </article>
    `;
}

function renderErrorPanel(message) {
    elements.guideKicker.textContent = "Guide";
    elements.guideTitle.textContent = "Unable to load guide";
    elements.guideDescription.textContent = message;
    elements.guideHighlights.innerHTML = "";
    elements.guideSections.innerHTML = `
        <article class="section-card">
            <h3>Sync error</h3>
            <div class="section-body">
                <p class="section-paragraph">${escapeHtml(message)}</p>
            </div>
        </article>
    `;
}

function renderArticlePanel(article) {
    elements.guideKicker.textContent = guideCategory(article.title);
    elements.guideTitle.textContent = article.title;
    elements.guideDescription.textContent = articleSummary(article);

    const highlights = [
        { label: "Category", value: guideCategory(article.title) },
        { label: "Updated", value: formatDate(article.modified_at || article.published_at) },
        { label: "Sections", value: `${article.sections.length} tracked` },
        { label: "FAQs", value: `${article.faqs.length} answers` }
    ];

    elements.guideHighlights.innerHTML = highlights.map((highlight) => `
        <article class="highlight-card">
            <span>${escapeHtml(highlight.label)}</span>
            <strong>${escapeHtml(highlight.value)}</strong>
        </article>
    `).join("");

    const sectionCards = article.sections.map((section) => `
        <article class="section-card">
            <h3>${escapeHtml(section.title)}</h3>
            <div class="section-body">
                ${section.summary ? `<p class="section-paragraph">${escapeHtml(section.summary)}</p>` : ""}
                ${section.bullets.length ? `
                    <ul class="section-list">
                        ${section.bullets.map((item) => `<li>${escapeHtml(item)}</li>`).join("")}
                    </ul>
                ` : ""}
            </div>
        </article>
    `);

    if (article.faqs.length) {
        sectionCards.push(`
            <article class="section-card">
                <h3>FAQ Highlights</h3>
                <div class="section-grid">
                    ${article.faqs.map((faq) => `
                        <div class="mini-panel">
                            <strong>${escapeHtml(faq.question)}</strong>
                            <p>${escapeHtml(faq.answer)}</p>
                        </div>
                    `).join("")}
                </div>
            </article>
        `);
    }

    if (!sectionCards.length) {
        sectionCards.push(`
            <article class="section-card">
                <h3>Article summary</h3>
                <div class="section-body">
                    <p class="section-paragraph">${escapeHtml(articleSummary(article))}</p>
                </div>
            </article>
        `);
    }

    elements.guideSections.innerHTML = sectionCards.join("");
}

function applySearchFilter() {
    const query = state.searchTerm.trim().toLowerCase();
    state.filteredArticles = state.articles.filter((article) => articleSearchText(article).includes(query));

    if (!state.filteredArticles.some((article) => article.slug === state.activeSlug)) {
        state.activeSlug = state.filteredArticles[0]?.slug || null;
    }

    renderGuideList();

    if (state.activeSlug) {
        const activeArticle = state.articleCache[state.activeSlug];
        if (activeArticle) {
            renderArticlePanel(activeArticle);
        } else {
            const activeListItem = state.filteredArticles.find((article) => article.slug === state.activeSlug);
            if (activeListItem) {
                renderLoadingPanel(activeListItem);
                void loadArticle(activeListItem.slug);
            }
        }
    } else {
        renderErrorPanel("No Sailor Piece guide is available for the current search.");
    }
}

async function loadFeed() {
    state.loadingFeed = true;
    state.feedError = "";
    setStatCards();

    try {
        const response = await fetch(FEED_API_URL, { cache: "no-store" });
        if (!response.ok) {
            throw new Error(`Guide feed returned HTTP ${response.status}.`);
        }

        const payload = await response.json();
        if (!payload || !Array.isArray(payload.articles)) {
            throw new Error("Guide feed payload was invalid.");
        }

        state.feedGeneratedAt = payload.generated_at || null;
        state.articles = sortArticles(payload.articles.map((article) => ({
            ...article,
            description: article.description || ""
        })));
        state.filteredArticles = [...state.articles];
        state.activeSlug = state.filteredArticles[0]?.slug || null;
        renderGuideList();
        setStatCards();

        if (state.activeSlug) {
            renderLoadingPanel(state.filteredArticles[0]);
            await loadArticle(state.activeSlug);
        } else {
            renderErrorPanel("No Sailor Piece guides were found in the automated feed.");
        }
    } catch (error) {
        state.feedError = error.message;
        renderGuideList();
        setStatCards();
        renderErrorPanel(error.message);
    } finally {
        state.loadingFeed = false;
        setStatCards();
    }
}

async function loadArticle(slug) {
    if (!slug) {
        return;
    }

    if (state.articleCache[slug]) {
        renderArticlePanel(state.articleCache[slug]);
        return;
    }

    state.loadingArticle = true;
    state.detailError = "";

    try {
        const response = await fetch(`${ARTICLE_API_URL}?slug=${encodeURIComponent(slug)}`, {
            cache: "no-store"
        });

        if (!response.ok) {
            throw new Error(`Article feed returned HTTP ${response.status}.`);
        }

        const article = await response.json();
        if (!article || !article.title || !Array.isArray(article.sections) || !Array.isArray(article.faqs)) {
            throw new Error("Article payload was invalid.");
        }

        state.articleCache[slug] = article;
        if (slug === state.activeSlug) {
            renderArticlePanel(article);
        }
    } catch (error) {
        state.detailError = error.message;
        if (slug === state.activeSlug) {
            renderErrorPanel(error.message);
        }
    } finally {
        state.loadingArticle = false;
    }
}

elements.guideSearchInput?.addEventListener("input", (event) => {
    state.searchTerm = event.target.value;
    applySearchFilter();
});

void loadFeed();
