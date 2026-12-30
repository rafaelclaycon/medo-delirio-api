// The admin's charts, drawn as SVG with no library. Colors come from the CSS classes
// `fill-s1`…`fill-s7` and `stroke-s1`…`stroke-s7` (admin.css), so light and dark mode
// are the stylesheet's business. Every chart comes with a tooltip that also works from
// the keyboard (Tab to the chart, then the arrow keys) and a table of the same numbers.

import { add, h, put, s } from './dom.js';
import { compact } from './format.js';

const MARGIN = { top: 20, right: 16, bottom: 26, left: 46 };
/** Stacks and legends go up to seven colors; anything past that is folded into this. */
export const OTHER = 'other';
export const MAX_SERIES = 7;

// MARK: - Shared pieces

// One observer for every chart. A chart that left the page is dropped the next time
// its size changes, which removing it from the page does.
const redraws = new WeakMap();
const observer = new ResizeObserver((entries) => {
    for (const entry of entries) {
        if (!entry.target.isConnected) {
            observer.unobserve(entry.target);
            continue;
        }
        redraws.get(entry.target)?.(Math.floor(entry.contentRect.width));
    }
});

/** Calls `draw(width)` whenever `el` changes width, starting once it's on the page. */
function responsive(el, draw) {
    let lastWidth = 0;
    redraws.set(el, (width) => {
        if (width > 0 && width !== lastWidth) {
            lastWidth = width;
            draw(width);
        }
    });
    observer.observe(el);
}

/** Round axis values from 0 to at least `max`. */
function ticksUpTo(max, { wholeNumbers = true, count = 4 } = {}) {
    if (!(max > 0)) return [0, 1];
    const rough = max / count;
    const magnitude = 10 ** Math.floor(Math.log10(rough));
    const normalized = rough / magnitude;
    let step = (normalized <= 1 ? 1 : normalized <= 2 ? 2 : normalized <= 5 ? 5 : 10) * magnitude;
    if (wholeNumbers) step = Math.max(1, step);
    const top = Math.ceil(max / step - 1e-9) * step;
    const ticks = [];
    for (let i = 0; i * step <= top + step / 2; i++) ticks.push(i * step);
    return ticks;
}

function linear(d0, d1, r0, r1) {
    const span = d1 - d0;
    return (value) => (span === 0 ? (r0 + r1) / 2 : r0 + ((value - d0) / span) * (r1 - r0));
}

/** The frame every plot shares: horizontal gridlines with their values, and a baseline. */
function axes(width, height, ticks, formatY) {
    const x0 = MARGIN.left;
    const x1 = width - MARGIN.right;
    const y0 = MARGIN.top;
    const y1 = height - MARGIN.bottom;
    const y = linear(0, ticks[ticks.length - 1], y1, y0);

    const grid = s('g', { 'aria-hidden': 'true' },
        ticks.map((tick) => [
            s('line', { class: tick === 0 ? 'axis-line' : 'grid-line', x1: x0, x2: x1, y1: y(tick), y2: y(tick) }),
            s('text', { class: 'tick', x: x0 - 8, y: y(tick), dy: '0.32em', 'text-anchor': 'end' }, formatY(tick)),
        ]),
    );
    return { x0, x1, y0, y1, y, grid };
}

/** X labels, thinned so they never touch. The latest one is always there. */
function xLabels(positions, labels, y, { x0, x1 }, minGap = 52) {
    const n = positions.length;
    const fit = Math.max(1, Math.floor((x1 - x0) / minGap));
    const every = Math.max(1, Math.ceil(n / fit));
    return s('g', { 'aria-hidden': 'true' },
        positions.map((x, i) => {
            if ((n - 1 - i) % every !== 0) return null;
            const anchor = x > x1 - 16 ? 'end' : x < x0 + 16 ? 'start' : 'middle';
            return s('text', { class: 'tick', x, y: y + 17, 'text-anchor': anchor }, labels[i]);
        }),
    );
}

/** The tooltip: the value leads, the name follows. */
function tooltip(plot) {
    const el = h('div', { class: 'tip', role: 'status', hidden: true });
    add(plot, el);
    return {
        show(x, y, { title, rows, footer }) {
            put(el,
                h('div', { class: 'tip-title' }, title),
                rows.map((row) => h('div', { class: 'tip-row' },
                    row.slot ? h('i', { class: `key bg-${row.slot}` }) : null,
                    h('strong', null, row.value),
                    row.name ? h('span', null, row.name) : null,
                )),
                footer ? h('div', { class: 'tip-footer' }, footer) : null,
            );
            el.hidden = false;
            // Past the middle, the tooltip goes to the left of the pointer.
            const flip = x > plot.clientWidth / 2;
            el.classList.toggle('flip', flip);
            el.style.left = `${x}px`;
            el.style.top = `${Math.max(0, y)}px`;
        },
        hide() {
            el.hidden = true;
        },
    };
}

/**
 * Pointer and keyboard selection along the x axis. `positions` are the x of each
 * step; the nearest one to the pointer is selected, so nobody has to hit a 2px line.
 */
function selectAlongX(svg, frame, positions, onSelect, onClear) {
    let selected = -1;
    const select = (index) => {
        selected = Math.max(0, Math.min(positions.length - 1, index));
        onSelect(selected);
    };
    const clearSelection = () => {
        selected = -1;
        onClear();
    };

    const hit = s('rect', {
        class: 'hit', x: frame.x0, y: frame.y0 - 8,
        width: Math.max(0, frame.x1 - frame.x0), height: frame.y1 - frame.y0 + 8,
    });
    hit.addEventListener('pointermove', (event) => {
        const x = event.clientX - svg.getBoundingClientRect().left;
        let nearest = 0;
        for (let i = 1; i < positions.length; i++) {
            if (Math.abs(positions[i] - x) < Math.abs(positions[nearest] - x)) nearest = i;
        }
        if (nearest !== selected) select(nearest);
    });
    hit.addEventListener('pointerleave', clearSelection);

    svg.addEventListener('keydown', (event) => {
        const move = { ArrowLeft: -1, ArrowRight: 1 }[event.key];
        if (!move) return;
        event.preventDefault();
        select(selected === -1 ? positions.length - 1 : selected + move);
    });
    svg.addEventListener('focus', () => {
        if (svg.matches(':focus-visible')) select(positions.length - 1);
    });
    svg.addEventListener('blur', clearSelection);
    return hit;
}

function legend(series, mark) {
    return h('ul', { class: 'legend' },
        series.map((item) => h('li', null, h('i', { class: `key ${mark} bg-${item.slot}` }), item.name)),
    );
}

/** The same numbers as the chart, for reading without hovering and for screen readers. */
function tableView(columns, rows) {
    return h('details', { class: 'table-view' },
        h('summary', null, 'Ver tabela'),
        h('div', { class: 'table-scroll' },
            h('table', null,
                h('thead', null, h('tr', null, columns.map((column) => h('th', { scope: 'col' }, column)))),
                h('tbody', null, rows.map((row) => h('tr', null,
                    row.map((cell, i) => (i === 0 ? h('th', { scope: 'row' }, cell) : h('td', null, cell))),
                ))),
            ),
        ),
    );
}

function chartFrame(label) {
    const plot = h('div', { class: 'plot' });
    const svg = s('svg', { role: 'img', 'aria-label': label, tabindex: 0 });
    add(plot, svg);
    return { plot, svg, tip: tooltip(plot) };
}

function path(points) {
    return points.map(([x, y], i) => `${i ? 'L' : 'M'}${x.toFixed(1)},${y.toFixed(1)}`).join('');
}

// MARK: - Line chart, one series

/**
 * One line over time, with a light wash under it.
 *
 * @param points `[{ t, y, tick, title, value }]`: `t` places the point (a timestamp),
 *   `tick` is its x label, `title` and `value` are what the tooltip says.
 * @param options.reference `{ y, label }`: a dashed horizontal line, e.g. the median.
 * @param options.marks `[{ t, label }]`: faint vertical lines with a letter on top.
 * @param options.trend `[{ t, y }]`: a dashed straight line over the data.
 */
export function lineChart(points, { label, slot = 's1', height = 220, formatY = compact, wholeNumbers = true, reference, marks = [], trend, table }) {
    const { plot, svg, tip } = chartFrame(label);

    responsive(plot, (width) => {
        const peak = Math.max(...points.map((p) => p.y), reference?.y ?? 0, ...(trend ?? []).map((p) => p.y));
        const frame = axes(width, height, ticksUpTo(peak, { wholeNumbers }), formatY);
        const x = linear(points[0].t, points[points.length - 1].t, frame.x0, frame.x1);
        const xs = points.map((p) => x(p.t));
        const line = points.map((p, i) => [xs[i], frame.y(p.y)]);

        const cross = s('line', { class: 'crosshair', y1: frame.y0, y2: frame.y1, visibility: 'hidden' });
        const dot = s('circle', { class: `dot fill-${slot}`, r: 5, visibility: 'hidden' });

        svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
        svg.setAttribute('height', height);
        put(svg,
            frame.grid,
            xLabels(xs, points.map((p) => p.tick), frame.y1, frame),
            marks.map((mark) => [
                s('line', { class: 'mark-line', x1: x(mark.t), x2: x(mark.t), y1: frame.y0, y2: frame.y1 }),
                s('text', { class: 'mark-label', x: x(mark.t), y: frame.y0 - 6, 'text-anchor': 'middle' }, mark.label),
            ]),
            s('path', { class: `area fill-${slot}`, d: `${path(line)}L${xs[xs.length - 1].toFixed(1)},${frame.y1}L${xs[0].toFixed(1)},${frame.y1}Z` }),
            s('path', { class: `line stroke-${slot}`, d: path(line) }),
            trend ? s('path', { class: 'trend-line', d: path(trend.map((p) => [x(p.t), frame.y(p.y)])) }) : null,
            reference ? [
                s('line', { class: 'reference-line', x1: frame.x0, x2: frame.x1, y1: frame.y(reference.y), y2: frame.y(reference.y) }),
                s('text', { class: 'reference-label', x: frame.x1, y: frame.y(reference.y) - 6, 'text-anchor': 'end' }, reference.label),
            ] : null,
            cross,
            dot,
            selectAlongX(svg, frame, xs, (i) => {
                for (const mark of [cross, dot]) mark.setAttribute('visibility', 'visible');
                cross.setAttribute('x1', xs[i]);
                cross.setAttribute('x2', xs[i]);
                dot.setAttribute('cx', xs[i]);
                dot.setAttribute('cy', line[i][1]);
                tip.show(xs[i], line[i][1] - 56, { title: points[i].title, rows: [{ value: points[i].value }] });
            }, () => {
                for (const mark of [cross, dot]) mark.setAttribute('visibility', 'hidden');
                tip.hide();
            }),
        );
    });

    return h('div', { class: 'chart' }, plot, table ? tableView(table.columns, table.rows) : null);
}

// MARK: - Line chart, several series

/**
 * A line per series over the same x steps.
 *
 * @param steps `[{ t, tick, title }]`
 * @param series `[{ name, slot, values }]`, `values` in the order of `steps`. A `null`
 *   value is a step the series has no number for: the line skips it.
 * @param options.formatValue the numbers in the tooltip and the table.
 * @param options.formatY the axis labels, `compact` numbers unless given.
 */
export function multiLineChart(steps, series, {
    label, height = 220, formatValue = compact, formatY = compact, wholeNumbers = true, firstColumn = 'Data',
}) {
    const { plot, svg, tip } = chartFrame(label);
    // Past a month and a half of points, dots crowd the line more than they help.
    const dots = steps.length <= 45;
    const has = (value) => value !== null && value !== undefined;

    responsive(plot, (width) => {
        const peak = Math.max(0, ...series.flatMap((item) => item.values.filter(has)));
        const frame = axes(width, height, ticksUpTo(peak, { wholeNumbers }), formatY);
        const x = linear(steps[0].t, steps[steps.length - 1].t, frame.x0, frame.x1);
        const xs = steps.map((step) => x(step.t));
        const cross = s('line', { class: 'crosshair', y1: frame.y0, y2: frame.y1, visibility: 'hidden' });

        /** The series as one path per unbroken run of numbers. */
        const runs = (values) => {
            const out = [];
            let run = [];
            values.forEach((value, i) => {
                if (has(value)) run.push([xs[i], frame.y(value)]);
                else if (run.length) {
                    out.push(run);
                    run = [];
                }
            });
            if (run.length) out.push(run);
            return out;
        };

        svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
        svg.setAttribute('height', height);
        put(svg,
            frame.grid,
            xLabels(xs, steps.map((step) => step.tick), frame.y1, frame),
            cross,
            series.map((item) => [
                runs(item.values).map((run) => s('path', { class: `line stroke-${item.slot}`, d: path(run) })),
                dots ? item.values.map((value, i) => (has(value)
                    ? s('circle', { class: `dot fill-${item.slot}`, cx: xs[i], cy: frame.y(value), r: 4 })
                    : null)) : null,
            ]),
            selectAlongX(svg, frame, xs, (i) => {
                cross.setAttribute('visibility', 'visible');
                cross.setAttribute('x1', xs[i]);
                cross.setAttribute('x2', xs[i]);
                tip.show(xs[i], frame.y0, {
                    title: steps[i].title,
                    rows: series
                        .filter((item) => has(item.values[i]))
                        .sort((a, b) => b.values[i] - a.values[i])
                        .map((item) => ({ slot: item.slot, value: formatValue(item.values[i]), name: item.name })),
                });
            }, () => {
                cross.setAttribute('visibility', 'hidden');
                tip.hide();
            }),
        );
    });

    return h('div', { class: 'chart' },
        plot,
        legend(series, 'key-line'),
        tableView(
            [firstColumn, ...series.map((item) => item.name)],
            steps.map((step, i) => [step.title, ...series.map((item) => (has(item.values[i]) ? formatValue(item.values[i]) : '–'))]),
        ),
    );
}

// MARK: - Stacked columns

/**
 * A column per step, split by series.
 *
 * @param steps `[{ tick, title }]`, one per column, evenly spaced.
 * @param series `[{ name, slot, values }]`, drawn bottom to top in this order.
 */
export function stackedColumnChart(steps, series, { label, height = 220, formatValue = compact, firstColumn = '', totalLabel = 'no total', labelGap = 40 }) {
    // One series is plain columns: no legend, and its total is the value itself.
    const single = series.length === 1;
    const { plot, svg, tip } = chartFrame(label);
    const totals = steps.map((_, i) => series.reduce((sum, item) => sum + item.values[i], 0));

    responsive(plot, (width) => {
        const frame = axes(width, height, ticksUpTo(Math.max(...totals)), compact);
        const band = (frame.x1 - frame.x0) / steps.length;
        const xs = steps.map((_, i) => frame.x0 + band * (i + 0.5));
        const barWidth = Math.max(2, Math.min(24, band - 4));
        const highlight = s('rect', { class: 'band', y: frame.y0, width: band, height: frame.y1 - frame.y0, visibility: 'hidden' });

        const columns = steps.map((_, i) => {
            let base = frame.y1;
            const segments = series.filter((item) => item.values[i] > 0);
            return segments.map((item, position) => {
                const top = base - (frame.y1 - frame.y(item.values[i]));
                const isLast = position === segments.length - 1;
                // 2px of surface between segments; the top one gets rounded corners.
                const y = isLast ? top : Math.min(base - 1, top + 2);
                const segment = columnSegment(xs[i] - barWidth / 2, y, barWidth, base - y, isLast ? Math.min(4, barWidth / 2) : 0);
                segment.setAttribute('class', `fill-${item.slot}`);
                base = top;
                return segment;
            });
        });

        svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
        svg.setAttribute('height', height);
        put(svg,
            frame.grid,
            xLabels(xs, steps.map((step) => step.tick), frame.y1, frame, labelGap),
            highlight,
            columns,
            selectAlongX(svg, frame, xs, (i) => {
                highlight.setAttribute('visibility', 'visible');
                highlight.setAttribute('x', xs[i] - band / 2);
                tip.show(xs[i], frame.y0, {
                    title: steps[i].title,
                    rows: series
                        .filter((item) => item.values[i] > 0)
                        .sort((a, b) => b.values[i] - a.values[i])
                        .map((item) => ({ slot: item.slot, value: formatValue(item.values[i]), name: item.name })),
                    footer: single ? null : `${formatValue(totals[i])} ${totalLabel}`,
                });
            }, () => {
                highlight.setAttribute('visibility', 'hidden');
                tip.hide();
            }),
        );
    });

    return h('div', { class: 'chart' },
        plot,
        single ? null : legend(series, 'key-box'),
        single
            ? tableView([firstColumn, series[0].name], steps.map((step, i) => [step.title, formatValue(totals[i])]))
            : tableView(
                [firstColumn, ...series.map((item) => item.name), 'Total'],
                steps.map((step, i) => [step.title, ...series.map((item) => formatValue(item.values[i])), formatValue(totals[i])]),
            ),
    );
}

/** A rectangle whose top corners are rounded by `radius`. */
function columnSegment(x, y, width, height, radius) {
    const r = Math.max(0, Math.min(radius, height));
    return s('path', {
        d: `M${x},${y + height}V${y + r}Q${x},${y} ${x + r},${y}H${x + width - r}Q${x + width},${y} ${x + width},${y + r}V${y + height}Z`,
    });
}

// MARK: - Ranked bars

/**
 * A list of named amounts, each with a bar: the form for "who has how much" (versions,
 * models, screens). The numbers are on every row, so it needs no tooltip or table.
 *
 * @param rows `[{ name, note, tag, tagTitle, value, detail, amount, slot, onSelect }]`:
 *   `amount` sizes the bar, `value` and `detail` are the text at the end of the row,
 *   `slot` gives one row its own color, and a row with `onSelect` is a button.
 */
export function rankedBars(rows, { slot = 's1', numbered = false } = {}) {
    const max = Math.max(1, ...rows.map((row) => row.amount));
    return h('ol', { class: `ranked${numbered ? ' numbered' : ''}` },
        rows.map((row) => {
            const content = [
                h('span', { class: 'ranked-name' },
                    row.name,
                    row.tag ? h('span', { class: 'tag', title: row.tagTitle }, row.tag) : null,
                    row.note ? h('small', null, row.note) : null,
                ),
                h('span', { class: 'ranked-value' }, h('strong', null, row.value), row.detail ? ` ${row.detail}` : null),
                h('span', { class: 'ranked-track' },
                    h('span', { class: `ranked-fill bg-${row.slot ?? slot}`, vars: { '--share': `${(row.amount / max) * 100}%` } }),
                ),
            ];
            return h('li', null, row.onSelect
                ? h('button', { type: 'button', class: 'ranked-row', onClick: row.onSelect }, content)
                : h('div', { class: 'ranked-row' }, content));
        }),
    );
}

/**
 * A tiny inline line for one row of a list: `values` oldest→newest, drawn to fill a fixed
 * box. No axes, no tooltip — just the shape of the period. The box stretches to its CSS
 * size, so a flat series still reads as flat.
 */
export function sparkline(values, { slot = 's1', width = 72, height = 22 } = {}) {
    const max = Math.max(1, ...values);
    const stepX = values.length > 1 ? width / (values.length - 1) : 0;
    const y = (value) => height - 1.5 - (value / max) * (height - 3);
    const points = values.map((value, i) => [i * stepX, y(value)]);
    const line = path(points);
    return s('svg', {
        class: 'spark', viewBox: `0 0 ${width} ${height}`, preserveAspectRatio: 'none', 'aria-hidden': 'true',
    },
        s('path', { class: `spark-area fill-${slot}`, d: `${line}L${width},${height}L0,${height}Z` }),
        s('path', { class: `spark-line stroke-${slot}`, d: line }),
    );
}

// MARK: - Stacked bars

/**
 * A row per name with one bar split by series: what a total is made of, for names too
 * long to sit under columns. Each row shows its total; the parts are in the tooltip of
 * each segment and in the table.
 *
 * @param rows `[{ name, values }]`, `values` in the order of `series`.
 * @param series `[{ name, slot }]`
 */
export function stackedBars(rows, series, { formatValue = compact, firstColumn = '' } = {}) {
    const totals = rows.map((row) => row.values.reduce((sum, value) => sum + value, 0));
    const max = Math.max(1, ...totals);
    return h('div', { class: 'chart' },
        h('ol', { class: 'ranked' },
            rows.map((row, i) => h('li', null, h('div', { class: 'ranked-row' },
                h('span', { class: 'ranked-name' }, row.name),
                h('span', { class: 'ranked-value' }, h('strong', null, formatValue(totals[i]))),
                h('span', { class: 'ranked-track stacked' },
                    series.map((item, j) => (row.values[j] > 0 ? h('span', {
                        class: `ranked-fill bg-${item.slot}`,
                        title: `${item.name}: ${formatValue(row.values[j])}`,
                        vars: { '--share': `${(row.values[j] / max) * 100}%` },
                    }) : null)),
                ),
            ))),
        ),
        legend(series, 'key-box'),
        tableView(
            [firstColumn, ...series.map((item) => item.name), 'Total'],
            rows.map((row, i) => [row.name, ...row.values.map(formatValue), formatValue(totals[i])]),
        ),
    );
}
