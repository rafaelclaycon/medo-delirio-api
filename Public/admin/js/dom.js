// Builds DOM nodes. Text always goes in as text nodes, never as HTML, so nothing that
// comes from the API (device names, screen names, later folder names) can run as code.

const SVG_NS = 'http://www.w3.org/2000/svg';

function build(el, props, children) {
    for (const [key, value] of Object.entries(props ?? {})) {
        if (value == null || value === false) continue;
        if (key === 'class') {
            el.setAttribute('class', value);
        } else if (key === 'vars') {
            // Set through the style object: the page's CSP refuses style attributes.
            for (const [name, v] of Object.entries(value)) el.style.setProperty(name, v);
        } else if (key.startsWith('on') && typeof value === 'function') {
            el.addEventListener(key.slice(2).toLowerCase(), value);
        } else {
            el.setAttribute(key, value === true ? '' : value);
        }
    }
    return add(el, ...children);
}

/**
 * Appends children the way `h` takes them: arrays are flattened, `null` and `false`
 * are skipped, anything that isn't a node becomes text. `Element.append` does none of
 * that (it would print "null"), so the page always goes through here.
 */
export function add(el, ...children) {
    for (const child of children.flat(Infinity)) {
        if (child == null || child === false) continue;
        el.append(child instanceof Node ? child : document.createTextNode(String(child)));
    }
    return el;
}

/** Replaces what's in `el` with `children`. */
export function put(el, ...children) {
    el.replaceChildren();
    return add(el, ...children);
}

/** An HTML element: `h('p', { class: 'note' }, 'text', child)`. */
export function h(tag, props, ...children) {
    return build(document.createElement(tag), props, children);
}

/** An SVG element. */
export function s(tag, props, ...children) {
    return build(document.createElementNS(SVG_NS, tag), props, children);
}
