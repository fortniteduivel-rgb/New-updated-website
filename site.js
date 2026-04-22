const pageRoot = document.documentElement;
const topbar = document.querySelector(".topbar");
const scrollableSelectors = [
    ".guide-dock",
    ".guide-panel",
    ".table-wrap",
    "[data-scroll-reveal]"
].join(", ");

const HEADER_HIDE_THRESHOLD = 72;
const HEADER_SHOW_DELTA = -1;
const HEADER_HIDE_DELTA = 3;

let lastScrollY = window.scrollY;
let pageScrollTimer = 0;
let isTicking = false;
const registeredScrollables = new WeakSet();

function markPageScrolling() {
    pageRoot.classList.add("is-page-scrolling");
    window.clearTimeout(pageScrollTimer);
    pageScrollTimer = window.setTimeout(() => {
        pageRoot.classList.remove("is-page-scrolling");
    }, 520);
}

function updateTopbarState() {
    if (!topbar) {
        lastScrollY = window.scrollY;
        return;
    }

    const currentScrollY = window.scrollY;
    const delta = currentScrollY - lastScrollY;

    if (currentScrollY <= HEADER_HIDE_THRESHOLD || delta <= HEADER_SHOW_DELTA) {
        topbar.classList.remove("is-hidden");
    } else if (currentScrollY > HEADER_HIDE_THRESHOLD && delta >= HEADER_HIDE_DELTA) {
        topbar.classList.add("is-hidden");
    }

    lastScrollY = currentScrollY;
}

function handlePageScroll() {
    markPageScrolling();

    if (isTicking) {
        return;
    }

    isTicking = true;
    window.requestAnimationFrame(() => {
        updateTopbarState();
        isTicking = false;
    });
}

function registerScrollableElement(element) {
    if (!element || registeredScrollables.has(element)) {
        return;
    }

    registeredScrollables.add(element);
    element.classList.add("scroll-reveal");

    let scrollTimer = 0;
    let lastElementScrollTop = element.scrollTop;
    element.addEventListener("scroll", () => {
        const currentScrollTop = element.scrollTop;
        const delta = currentScrollTop - lastElementScrollTop;

        markPageScrolling();
        element.classList.add("is-scrolling");

        if (topbar) {
            if (currentScrollTop <= HEADER_HIDE_THRESHOLD || delta <= HEADER_SHOW_DELTA) {
                topbar.classList.remove("is-hidden");
            } else if (currentScrollTop > HEADER_HIDE_THRESHOLD && delta >= HEADER_HIDE_DELTA) {
                topbar.classList.add("is-hidden");
            }
        }

        lastElementScrollTop = currentScrollTop;
        window.clearTimeout(scrollTimer);
        scrollTimer = window.setTimeout(() => {
            element.classList.remove("is-scrolling");
        }, 520);
    }, { passive: true });

    element.addEventListener("wheel", event => {
        if (!topbar) {
            return;
        }

        if (event.deltaY < 0) {
            topbar.classList.remove("is-hidden");
            return;
        }

        if (event.deltaY > 0 && element.scrollTop > HEADER_HIDE_THRESHOLD) {
            topbar.classList.add("is-hidden");
        }
    }, { passive: true });
}

function registerScrollables(root = document) {
    root.querySelectorAll(scrollableSelectors).forEach(registerScrollableElement);
}

function watchForScrollableContent() {
    if (!document.body || typeof MutationObserver === "undefined") {
        return;
    }

    const observer = new MutationObserver(mutations => {
        mutations.forEach(mutation => {
            mutation.addedNodes.forEach(node => {
                if (!(node instanceof Element)) {
                    return;
                }

                if (node.matches(scrollableSelectors)) {
                    registerScrollableElement(node);
                }

                registerScrollables(node);
            });
        });
    });

    observer.observe(document.body, {
        childList: true,
        subtree: true
    });
}

function initSiteChrome() {
    updateTopbarState();
    registerScrollables();
    watchForScrollableContent();
}

window.addEventListener("scroll", handlePageScroll, { passive: true });

if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initSiteChrome, { once: true });
} else {
    initSiteChrome();
}
