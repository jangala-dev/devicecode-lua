// Chartist v2.2.1, bundled from user-supplied upstream TypeScript source.
// Copyright upstream contributors; see LICENSE-MIT in this vendor directory.
const __modules = {
0:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.lineChartConfig = lineChartConfig;
exports.createLineChart = createLineChart;
exports.lineChart = lineChart;
const line_1 = __require(1);
const cartesian_1 = __require(33);
const factories_1 = __require(37);
const utils_1 = __require(7);
const lineDefaults_1 = __require(38);
const preset_1 = __require(39);
function labelStepAxis(stretch) {
    const step = (0, factories_1.stepAxis)();
    return {
        kind: 'step',
        create: context => step.create({
            ...context,
            options: {
                ...context.options,
                ticks: context.labels,
                stretch
            }
        })
    };
}
function axesConfig(options) {
    const { axisX, axisY } = options;
    const x = {
        ...axisX,
        type: axisX.type ?? labelStepAxis(options.fullWidth)
    };
    const y = axisY.type === undefined
        ? {
            ...axisY,
            type: (0, factories_1.autoScaleAxis)(),
            high: (0, utils_1.isNumeric)(options.high) ? options.high : axisY.high,
            low: (0, utils_1.isNumeric)(options.low) ? options.low : axisY.low,
            referenceValue: axisY.referenceValue ?? options.referenceValue
        }
        : { ...axisY, type: axisY.type };
    return { x, y, reverseData: options.reverseData };
}
const lineSpec = {
    kind: 'line',
    defaults: lineDefaults_1.lineDefaults,
    config(data, preset) {
        const options = preset;
        const axisOptions = options;
        const { below = [], above = [] } = options.layers ?? {};
        return {
            data,
            axes: (0, cartesian_1.presetAxes)(axesConfig(options)),
            padding: options.chartPadding,
            width: options.width,
            height: options.height,
            viewBox: options.viewBox,
            className: options.classNames.chart,
            labels: options.labels,
            layers: [
                (0, preset_1.gridLayer)(axisOptions),
                ...below,
                (0, preset_1.seriesGroup)((0, line_1.line)({
                    lineSmooth: options.lineSmooth,
                    showPoint: options.showPoint,
                    showLine: options.showLine,
                    showArea: options.showArea,
                    areaBase: options.areaBase,
                    overrides: options.series,
                    reverseData: options.reverseData,
                    classNames: options.classNames
                })),
                ...above,
                (0, preset_1.labelLayer)(axisOptions)
            ]
        };
    }
};
function lineChartConfig(data, options = {}) {
    return (0, preset_1.presetConfig)(lineSpec, data, options);
}
function createLineChart(target, data, options = {}, responsiveOptions, plugins) {
    return (0, preset_1.createPreset)(lineSpec, target, data, options, responsiveOptions, plugins ?? options.plugins);
}
function lineChart(target, data, options = {}, responsiveOptions) {
    return createLineChart(target, data, options, responsiveOptions).handle;
}

},
1:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.line = line;
const data_1 = __require(2);
const lang_1 = __require(8);
const serialize_1 = __require(9);
const node_1 = __require(11);
const utils_1 = __require(7);
const path_1 = __require(12);
const DEFAULTS = {
    lineSmooth: true,
    showPoint: true,
    showLine: true,
    showArea: false,
    areaBase: 0
};
const CLASS_NAMES = {
    series: 'ct-series',
    line: 'ct-line',
    point: 'ct-point',
    area: 'ct-area'
};
function rawSeries(series) {
    return {
        name: series.name,
        className: series.className,
        meta: series.meta,
        data: series.values
    };
}
function seriesOption(series, options, key) {
    const fallback = (options[key] ?? DEFAULTS[key]);
    if ((0, utils_1.safeHasProperty)(series, 'name') &&
        series.name &&
        options.overrides?.[series.name]) {
        const value = options.overrides[series.name][key];
        return (value === undefined ? fallback : value);
    }
    return fallback;
}
function line(options = {}) {
    const classNames = { ...CLASS_NAMES, ...options.classNames };
    return {
        type: 'line',
        coordinates: ['cartesian'],
        axes: { x: options.x, y: options.y },
        series: options.series,
        compose({ data, area, axes, normalized, seriesIndexes }) {
            const { x: axisX, y: axisY } = axes;
            if (!axisX || !axisY || !normalized) {
                throw new Error('Layer "line" needs an x and a y axis');
            }
            if (seriesIndexes && options.reverseData) {
                throw new Error('Layer "line": a series selection can\'t be combined with reverseData');
            }
            const shift = (0, path_1.centerShift)(axisX, options.align);
            const order = data.series.map((_, i) => i);
            if (options.reverseData) {
                order.reverse();
            }
            return order.map((dataIndex, localIndex) => {
                const seriesIndex = seriesIndexes?.[dataIndex] ?? localIndex;
                const series = rawSeries(data.series[dataIndex]);
                const values = normalized.series[localIndex];
                const seriesName = (0, utils_1.safeHasProperty)(series, 'name') && series.name;
                const seriesClassName = (0, utils_1.safeHasProperty)(series, 'className') && series.className;
                const seriesMeta = (0, utils_1.safeHasProperty)(series, 'meta')
                    ? series.meta
                    : undefined;
                const smoothing = (0, path_1.interpolationOf)(seriesOption(series, options, 'lineSmooth'));
                const path = (0, path_1.seriesPath)(values, { x: axisX, y: axisY }, area, shift, smoothing, valueIndex => (0, data_1.getMetaData)(series, options.reverseData ? values.length - 1 - valueIndex : valueIndex));
                const seriesContext = { series, seriesIndex, meta: seriesMeta };
                let children = [];
                if (seriesOption(series, options, 'showPoint')) {
                    children = path.pathElements.map(pathElement => {
                        const { data: pathElementData } = pathElement;
                        const value = pathElementData?.value;
                        const x = (0, utils_1.safeHasProperty)(value, 'x') ? value.x : undefined;
                        const y = (0, utils_1.safeHasProperty)(value, 'y') ? value.y : undefined;
                        return (0, node_1.node)('line', {
                            x1: pathElement.x,
                            y1: pathElement.y,
                            x2: pathElement.x + 0.01,
                            y2: pathElement.y,
                            ...(pathElementData && {
                                'ct:value': [x, y].filter(utils_1.isNumeric).join(','),
                                'ct:meta': (0, serialize_1.serialize)(pathElementData.meta)
                            })
                        }, classNames.point, {
                            role: 'point',
                            ctx: {
                                ...seriesContext,
                                valueIndex: pathElementData?.valueIndex || 0,
                                value,
                                meta: pathElementData?.meta,
                                x: pathElement.x,
                                y: pathElement.y
                            }
                        });
                    });
                }
                if (seriesOption(series, options, 'showLine')) {
                    children = [
                        (0, node_1.node)('path', { d: path.stringify() }, classNames.line, {
                            role: 'line',
                            ctx: { ...seriesContext, values, path: path.clone(), smoothing }
                        }),
                        ...children
                    ];
                }
                if (seriesOption(series, options, 'showArea') && axisY.range) {
                    const areaBase = Math.max(Math.min(seriesOption(series, options, 'areaBase'), axisY.range.max), axisY.range.min);
                    const areaBaseProjected = area.y1 - axisY.project(areaBase);
                    path
                        .splitByCommand('M')
                        .filter(segment => segment.pathElements.length > 1)
                        .map(segment => {
                        const first = segment.pathElements[0];
                        const last = segment.pathElements[segment.pathElements.length - 1];
                        return segment
                            .clone(true)
                            .position(0)
                            .remove(1)
                            .move(first.x, areaBaseProjected)
                            .line(first.x, first.y, false, first.data)
                            .position(segment.pathElements.length + 1)
                            .line(last.x, areaBaseProjected);
                    })
                        .forEach(areaPath => {
                        children = [
                            (0, node_1.node)('path', { d: areaPath.stringify() }, classNames.area, {
                                role: 'area',
                                ctx: {
                                    ...seriesContext,
                                    values,
                                    path: areaPath.clone(),
                                    smoothing
                                }
                            }),
                            ...children
                        ];
                    });
                }
                const group = (0, node_1.node)('g', {
                    'ct:series-name': seriesName || undefined,
                    'ct:meta': seriesMeta
                        ? (0, serialize_1.serialize)(seriesMeta)
                        : undefined
                }, `${classNames.series} ${seriesClassName ||
                    `${classNames.series}-${(0, lang_1.alphaNumerate)(seriesIndex)}`}`, { role: 'series', ctx: seriesContext });
                return (0, node_1.withFields)(group, { children });
            });
        }
    };
}

},
2:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.getMetaData = getMetaData;
exports.isDataHoleValue = isDataHoleValue;
exports.isArrayOfSeries = isArrayOfSeries;
exports.isMultiValue = isMultiValue;
exports.getMultiValue = getMultiValue;
const utils_1 = __require(3);
function getMetaData(seriesData, index) {
    const value = Array.isArray(seriesData)
        ? seriesData[index]
        : (0, utils_1.safeHasProperty)(seriesData, 'data')
            ? seriesData.data[index]
            : null;
    return (0, utils_1.safeHasProperty)(value, 'meta') ? value.meta : undefined;
}
function isDataHoleValue(value) {
    return (value === null ||
        value === undefined ||
        (typeof value === 'number' && isNaN(value)));
}
function isArrayOfSeries(value) {
    return (Array.isArray(value) &&
        value.every(_ => Array.isArray(_) || (0, utils_1.safeHasProperty)(_, 'data')));
}
function isMultiValue(value) {
    return (typeof value === 'object' &&
        value !== null &&
        (Reflect.has(value, 'x') || Reflect.has(value, 'y')));
}
function getMultiValue(value, dimension = 'y') {
    if (isMultiValue(value) && (0, utils_1.safeHasProperty)(value, dimension)) {
        return (0, utils_1.getNumberOrUndefined)(value[dimension]);
    }
    else {
        return (0, utils_1.getNumberOrUndefined)(value);
    }
}

},
3:function(module,exports){
"use strict";
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __exportStar = (this && this.__exportStar) || function(m, exports) {
    for (var p in m) if (p !== "default" && !Object.prototype.hasOwnProperty.call(exports, p)) __createBinding(exports, m, p);
};
Object.defineProperty(exports, "__esModule", { value: true });
__exportStar(__require(4), exports);
__exportStar(__require(5), exports);
__exportStar(__require(6), exports);
__exportStar(__require(7), exports);

},
4:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });

},
5:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.extend = extend;
function extend(target = {}, ...sources) {
    for (let i = 0; i < sources.length; i++) {
        const source = sources[i];
        const targetProto = Object.getPrototypeOf(target);
        for (const prop in source) {
            if (targetProto !== null && prop in targetProto) {
                continue;
            }
            const sourceProp = source[prop];
            if (typeof sourceProp === 'object' &&
                sourceProp !== null &&
                !Array.isArray(sourceProp)) {
                const targetProp = target[prop];
                target[prop] = extend(typeof targetProp === 'object' && targetProp !== null
                    ? targetProp
                    : {}, sourceProp);
            }
            else {
                target[prop] = sourceProp;
            }
        }
    }
    return target;
}

},
6:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.serialMap = exports.sum = exports.noop = void 0;
exports.times = times;
const noop = (n) => n;
exports.noop = noop;
function times(length, filler) {
    return Array.from({ length }, filler ? (_, i) => filler(i) : () => void 0);
}
const sum = (previous, current) => previous + (current ? current : 0);
exports.sum = sum;
const serialMap = (array, callback) => times(Math.max(...array.map(element => element.length)), index => callback(...array.map(element => element[index])));
exports.serialMap = serialMap;

},
7:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.safeHasProperty = safeHasProperty;
exports.isNumeric = isNumeric;
exports.isFalseyButZero = isFalseyButZero;
exports.getNumberOrUndefined = getNumberOrUndefined;
exports.isArrayOfArrays = isArrayOfArrays;
exports.each = each;
function safeHasProperty(target, property) {
    return (target !== null &&
        typeof target === 'object' &&
        Reflect.has(target, property));
}
function isNumeric(value) {
    return value !== null && isFinite(value);
}
function isFalseyButZero(value) {
    return !value && value !== 0;
}
function getNumberOrUndefined(value) {
    return isNumeric(value) ? Number(value) : undefined;
}
function isArrayOfArrays(data) {
    if (!Array.isArray(data)) {
        return false;
    }
    return data.every(Array.isArray);
}
function each(list, callback, reverse = false) {
    let index = 0;
    list[reverse ? 'reduceRight' : 'reduce']((_, item, itemIndex) => callback(item, index++, itemIndex), void 0);
}

},
8:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ensureUnit = ensureUnit;
exports.quantity = quantity;
exports.alphaNumerate = alphaNumerate;
function ensureUnit(value, unit) {
    if (typeof value === 'number') {
        return value + unit;
    }
    return value;
}
function quantity(input) {
    if (typeof input === 'string') {
        const match = /^([+-]?\d*\.?\d+)\s*(.*)$/.exec(input);
        return {
            value: match ? +match[1] : 0,
            unit: match?.[2] || undefined
        };
    }
    return {
        value: Number(input)
    };
}
function alphaNumerate(n) {
    return String.fromCharCode(97 + (n % 26));
}

},
9:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.serialize = serialize;
exports.deserialize = deserialize;
const constants_1 = __require(10);
function serialize(data) {
    let serialized = '';
    if (data === null || data === undefined) {
        return data;
    }
    else if (typeof data === 'number') {
        serialized = '' + data;
    }
    else if (typeof data === 'object') {
        serialized = JSON.stringify({ data: data });
    }
    else {
        serialized = String(data);
    }
    return Object.keys(constants_1.escapingMap).reduce((result, key) => result.replaceAll(key, constants_1.escapingMap[key]), serialized);
}
function deserialize(data) {
    if (typeof data !== 'string') {
        return data;
    }
    if (data === 'NaN') {
        return NaN;
    }
    data = Object.keys(constants_1.escapingMap).reduce((result, key) => result.replaceAll(constants_1.escapingMap[key], key), data);
    let parsedData = data;
    if (typeof data === 'string') {
        try {
            parsedData = JSON.parse(data);
            parsedData = parsedData.data !== undefined ? parsedData.data : parsedData;
        }
        catch (e) {
        }
    }
    return parsedData;
}

},
10:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.escapingMap = exports.precision = exports.namespaces = void 0;
exports.namespaces = {
    svg: 'http://www.w3.org/2000/svg',
    xmlns: 'http://www.w3.org/2000/xmlns/',
    xhtml: 'http://www.w3.org/1999/xhtml',
    xlink: 'http://www.w3.org/1999/xlink',
    ct: 'http://gionkunz.github.com/chartist-js/ct'
};
exports.precision = 8;
exports.escapingMap = {
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#039;'
};

},
11:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.withFields = withFields;
exports.node = node;
const splitClasses = (names) => names.split(/\s+/).filter(Boolean);
const builder = {
    attr(attributes) {
        const attrs = { ...this.attrs };
        for (const [name, value] of Object.entries(attributes)) {
            if (value === undefined || value === null) {
                delete attrs[name];
            }
            else {
                attrs[name] = value;
            }
        }
        return withFields(this, { attrs });
    },
    addClass(names) {
        const added = splitClasses(names).filter((name, i, all) => !this.classes.includes(name) && all.indexOf(name) === i);
        return added.length
            ? withFields(this, { classes: [...this.classes, ...added] })
            : this;
    },
    removeClass(names) {
        const removed = splitClasses(names);
        return withFields(this, {
            classes: this.classes.filter(name => !removed.includes(name))
        });
    },
    append(child, insertFirst = false) {
        return withFields(this, {
            children: insertFirst
                ? [child, ...this.children]
                : [...this.children, child]
        });
    },
    remove(child) {
        return withFields(this, {
            children: this.children.filter(existing => existing !== child)
        });
    },
    replace(child, next) {
        return withFields(this, {
            children: this.children.map(existing => existing === child ? next : existing)
        });
    },
    text(content) {
        return withFields(this, { content });
    },
    empty() {
        return withFields(this, { children: [], content: undefined });
    }
};
function create(fields) {
    const created = Object.create(builder);
    for (const [field, value] of Object.entries(fields)) {
        if (value !== undefined) {
            created[field] = value;
        }
    }
    return created;
}
function withFields(source, changes) {
    return create({ ...source, ...changes });
}
function node(name, attributes = {}, className = '', meta = {}) {
    const attrs = {};
    for (const [attr, value] of Object.entries(attributes)) {
        if (value !== undefined && value !== null) {
            attrs[attr] = value;
        }
    }
    return create({
        name,
        attrs,
        classes: [...new Set(splitClasses(className))],
        children: [],
        ...meta
    });
}

},
12:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.interpolationOf = interpolationOf;
exports.centerShift = centerShift;
exports.seriesPath = seriesPath;
exports.reversePath = reversePath;
const monotoneCubic_1 = __require(13);
const none_1 = __require(32);
const SvgPath_1 = __require(30);
function interpolationOf(lineSmooth) {
    return typeof lineSmooth === 'function'
        ? lineSmooth
        : lineSmooth
            ? (0, monotoneCubic_1.monotoneCubic)()
            : (0, none_1.none)();
}
function centerShift(axisX, align) {
    return align === 'center' && axisX.kind === 'step' && !axisX.stretch
        ? (axisX.step ?? 0) / 2
        : 0;
}
function seriesPath(values, axes, area, shift, interpolation, meta = () => undefined) {
    const pathCoordinates = [];
    const pathData = [];
    values.forEach((value, valueIndex) => {
        pathCoordinates.push(area.x1 + shift + axes.x.project(value, valueIndex, values), area.y1 - axes.y.project(value, valueIndex, values));
        pathData.push({ value, valueIndex, meta: meta(valueIndex) });
    });
    return interpolation(pathCoordinates, pathData);
}
function reversePath(path) {
    const reversed = new SvgPath_1.SvgPath();
    const elements = path.pathElements;
    for (let i = elements.length - 1; i >= 0; i--) {
        const element = elements[i];
        const target = elements[i - 1];
        if (i === elements.length - 1 || elements[i + 1].command === 'M') {
            reversed.move(element.x, element.y, false, element.data);
        }
        if (element.command === 'M' || !target) {
            continue;
        }
        if (element.command === 'C') {
            const curve = element;
            reversed.curve(curve.x2, curve.y2, curve.x1, curve.y1, target.x, target.y, false, target.data);
        }
        else if (element.command === 'L') {
            reversed.line(target.x, target.y, false, target.data);
        }
        else {
            throw new Error(`Chartist: can't reverse a path with "${element.command}" commands`);
        }
    }
    return reversed;
}

},
13:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.monotoneCubic = monotoneCubic;
const core_1 = __require(14);
const svg_1 = __require(29);
const none_1 = __require(32);
function splitByDirection(segment) {
    const { pathCoordinates, valueData } = segment;
    const pieces = [];
    let direction = 0;
    for (let i = 0; i < pathCoordinates.length; i += 2) {
        const dx = i >= 2 ? pathCoordinates[i] - pathCoordinates[i - 2] : 0;
        const sign = Math.sign(dx);
        if (i === 0 || sign === 0 || (direction !== 0 && sign !== direction)) {
            pieces.push({ pathCoordinates: [], valueData: [] });
            direction = 0;
        }
        else {
            direction = sign;
        }
        const piece = pieces[pieces.length - 1];
        piece.pathCoordinates.push(pathCoordinates[i], pathCoordinates[i + 1]);
        piece.valueData.push(valueData[i / 2]);
    }
    return pieces;
}
function monotoneCubic(options) {
    const finalOptions = {
        fillHoles: false,
        ...options
    };
    return function monotoneCubicInterpolation(pathCoordinates, valueData) {
        const segments = (0, core_1.splitIntoSegments)(pathCoordinates, valueData, {
            fillHoles: finalOptions.fillHoles
        }).flatMap(splitByDirection);
        if (!segments.length) {
            return (0, none_1.none)()([], []);
        }
        else if (segments.length > 1) {
            return svg_1.SvgPath.join(segments.map(segment => monotoneCubicInterpolation(segment.pathCoordinates, segment.valueData)));
        }
        else {
            pathCoordinates = segments[0].pathCoordinates;
            valueData = segments[0].valueData;
            if (pathCoordinates.length <= 4) {
                return (0, none_1.none)()(pathCoordinates, valueData);
            }
            const xs = [];
            const ys = [];
            const n = pathCoordinates.length / 2;
            const ms = [];
            const ds = [];
            const dys = [];
            const dxs = [];
            for (let i = 0; i < n; i++) {
                xs[i] = pathCoordinates[i * 2];
                ys[i] = pathCoordinates[i * 2 + 1];
            }
            for (let i = 0; i < n - 1; i++) {
                dys[i] = ys[i + 1] - ys[i];
                dxs[i] = xs[i + 1] - xs[i];
                ds[i] = dys[i] / dxs[i];
            }
            ms[0] = ds[0];
            ms[n - 1] = ds[n - 2];
            for (let i = 1; i < n - 1; i++) {
                if (ds[i] === 0 || ds[i - 1] === 0 || ds[i - 1] > 0 !== ds[i] > 0) {
                    ms[i] = 0;
                }
                else {
                    ms[i] =
                        (3 * (dxs[i - 1] + dxs[i])) /
                            ((2 * dxs[i] + dxs[i - 1]) / ds[i - 1] +
                                (dxs[i] + 2 * dxs[i - 1]) / ds[i]);
                    if (!isFinite(ms[i])) {
                        ms[i] = 0;
                    }
                }
            }
            const path = new svg_1.SvgPath().move(xs[0], ys[0], false, valueData[0]);
            for (let i = 0; i < n - 1; i++) {
                path.curve(xs[i] + dxs[i] / 3, ys[i] + (ms[i] * dxs[i]) / 3, xs[i + 1] - dxs[i] / 3, ys[i + 1] - (ms[i + 1] * dxs[i]) / 3, xs[i + 1], ys[i + 1], false, valueData[i + 1]);
            }
            return path;
        }
    };
}

},
14:function(module,exports){
"use strict";
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __exportStar = (this && this.__exportStar) || function(m, exports) {
    for (var p in m) if (p !== "default" && !Object.prototype.hasOwnProperty.call(exports, p)) __createBinding(exports, m, p);
};
Object.defineProperty(exports, "__esModule", { value: true });
__exportStar(__require(10), exports);
__exportStar(__require(8), exports);
__exportStar(__require(15), exports);
__exportStar(__require(16), exports);
__exportStar(__require(22), exports);
__exportStar(__require(27), exports);
__exportStar(__require(28), exports);

},
15:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.EPSILON = void 0;
exports.orderOfMagnitude = orderOfMagnitude;
exports.projectLength = projectLength;
exports.roundWithPrecision = roundWithPrecision;
exports.rho = rho;
exports.polarToCartesian = polarToCartesian;
const constants_1 = __require(10);
exports.EPSILON = 2.221e-16;
function orderOfMagnitude(value) {
    return Math.floor(Math.log(Math.abs(value)) / Math.LN10);
}
function projectLength(axisLength, length, bounds) {
    return (length / bounds.range) * axisLength;
}
function roundWithPrecision(value, digits) {
    const precision = Math.pow(10, digits ?? constants_1.precision);
    return Math.round(value * precision) / precision;
}
function rho(num) {
    if (num === 1 || !Number.isFinite(num)) {
        return num;
    }
    function gcd(p, q) {
        for (let i = 0; i < 1000 && Number.isFinite(p) && q !== 0; i++) {
            const remainder = p % q;
            if (remainder === 0) {
                return q;
            }
            p = q;
            q = remainder;
        }
        return NaN;
    }
    function f(x) {
        return x * x + 1;
    }
    let x1 = 2;
    let x2 = 2;
    let divisor;
    if (num % 2 === 0) {
        return 2;
    }
    do {
        x1 = f(x1) % num;
        x2 = f(f(x2)) % num;
        divisor = gcd(Math.abs(x1 - x2), num);
    } while (divisor === 1);
    return divisor;
}
function polarToCartesian(centerX, centerY, radius, angleInDegrees) {
    const angleInRadians = ((angleInDegrees - 90) * Math.PI) / 180.0;
    return {
        x: centerX + radius * Math.cos(angleInRadians),
        y: centerY + radius * Math.sin(angleInRadians)
    };
}

},
16:function(module,exports){
"use strict";
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __exportStar = (this && this.__exportStar) || function(m, exports) {
    for (var p in m) if (p !== "default" && !Object.prototype.hasOwnProperty.call(exports, p)) __createBinding(exports, m, p);
};
Object.defineProperty(exports, "__esModule", { value: true });
__exportStar(__require(17), exports);
__exportStar(__require(2), exports);
__exportStar(__require(18), exports);
__exportStar(__require(20), exports);
__exportStar(__require(21), exports);
__exportStar(__require(9), exports);

},
17:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.getBounds = getBounds;
const math_1 = __require(15);
function getBounds(axisLength, highLow, scaleMinSpace, onlyInteger = false) {
    const bounds = {
        high: highLow.high,
        low: highLow.low,
        valueRange: 0,
        oom: 0,
        step: 0,
        min: 0,
        max: 0,
        range: 0,
        numberOfSteps: 0,
        values: []
    };
    bounds.valueRange = bounds.high - bounds.low;
    bounds.oom = (0, math_1.orderOfMagnitude)(bounds.valueRange);
    bounds.step = Math.pow(10, bounds.oom);
    bounds.min = Math.floor(bounds.low / bounds.step) * bounds.step;
    bounds.max = Math.ceil(bounds.high / bounds.step) * bounds.step;
    bounds.range = bounds.max - bounds.min;
    bounds.numberOfSteps = Math.round(bounds.range / bounds.step);
    const length = (0, math_1.projectLength)(axisLength, bounds.step, bounds);
    const scaleUp = length < scaleMinSpace;
    const smallestFactor = onlyInteger ? (0, math_1.rho)(bounds.range) : 0;
    if (onlyInteger && (0, math_1.projectLength)(axisLength, 1, bounds) >= scaleMinSpace) {
        bounds.step = 1;
    }
    else if (onlyInteger &&
        smallestFactor < bounds.step &&
        (0, math_1.projectLength)(axisLength, smallestFactor, bounds) >= scaleMinSpace) {
        bounds.step = smallestFactor;
    }
    else {
        let optimizationCounter = 0;
        for (;;) {
            if (scaleUp &&
                (0, math_1.projectLength)(axisLength, bounds.step, bounds) <= scaleMinSpace) {
                bounds.step *= 2;
            }
            else if (!scaleUp &&
                (0, math_1.projectLength)(axisLength, bounds.step / 2, bounds) >= scaleMinSpace) {
                bounds.step /= 2;
                if (onlyInteger && bounds.step % 1 !== 0) {
                    bounds.step *= 2;
                    break;
                }
            }
            else {
                break;
            }
            if (optimizationCounter++ > 1000) {
                throw new Error('Exceeded maximum number of iterations while optimizing scale step!');
            }
        }
    }
    bounds.step = Math.max(bounds.step, math_1.EPSILON);
    function safeIncrement(value, increment) {
        if (value === (value += increment)) {
            value *= 1 + (increment > 0 ? math_1.EPSILON : -math_1.EPSILON);
        }
        return value;
    }
    let newMin = bounds.min;
    let newMax = bounds.max;
    while (newMin + bounds.step <= bounds.low) {
        newMin = safeIncrement(newMin, bounds.step);
    }
    while (newMax - bounds.step >= bounds.high) {
        newMax = safeIncrement(newMax, -bounds.step);
    }
    bounds.min = newMin;
    bounds.max = newMax;
    bounds.range = bounds.max - bounds.min;
    const values = [];
    for (let i = bounds.min; i <= bounds.max; i = safeIncrement(i, bounds.step)) {
        const value = (0, math_1.roundWithPrecision)(i);
        if (value !== values[values.length - 1]) {
            values.push(value);
        }
    }
    bounds.values = values;
    return bounds;
}

},
18:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.getHighLow = getHighLow;
const utils_1 = __require(3);
const data_1 = __require(2);
const range_1 = __require(19);
function getHighLow(data, options, dimension, extent) {
    options = {
        ...options,
        ...(dimension ? (dimension === 'x' ? options.axisX : options.axisY) : {})
    };
    const highLow = {
        high: options.high === undefined ? -Number.MAX_VALUE : +options.high,
        low: options.low === undefined ? Number.MAX_VALUE : +options.low
    };
    const findHigh = options.high === undefined;
    const findLow = options.low === undefined;
    function recursiveHighLow(sourceData) {
        if ((0, data_1.isDataHoleValue)(sourceData)) {
            return;
        }
        else if (Array.isArray(sourceData)) {
            for (let i = 0; i < sourceData.length; i++) {
                recursiveHighLow(sourceData[i]);
            }
        }
        else {
            const value = Number(dimension && (0, utils_1.safeHasProperty)(sourceData, dimension)
                ? sourceData[dimension]
                : sourceData);
            if (findHigh && value > highLow.high) {
                highLow.high = value;
            }
            if (findLow && value < highLow.low) {
                highLow.low = value;
            }
        }
    }
    if (findHigh || findLow) {
        recursiveHighLow(data);
    }
    if (extent) {
        if (findHigh) {
            highLow.high = Math.max(extent.high, highLow.high);
        }
        if (findLow) {
            highLow.low = Math.min(extent.low, highLow.low);
        }
    }
    if (options.referenceValue || options.referenceValue === 0) {
        if (findHigh) {
            highLow.high = Math.max(options.referenceValue, highLow.high);
        }
        if (findLow) {
            highLow.low = Math.min(options.referenceValue, highLow.low);
        }
    }
    return (0, range_1.nonEmptyRange)(highLow);
}

},
19:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.nonEmptyRange = nonEmptyRange;
function nonEmptyRange(highLow) {
    const { high, low } = highLow;
    if (high > low) {
        return { high, low };
    }
    if (low === 0) {
        return { high: 1, low };
    }
    if (low < 0) {
        return { high: 0, low };
    }
    if (high > 0) {
        return { high, low: 0 };
    }
    return { high: 1, low: 0 };
}

},
20:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.normalizeData = normalizeData;
const utils_1 = __require(3);
const data_1 = __require(2);
function normalizeData(data, reverse = false, multi, distributed) {
    let labelCount;
    const normalized = {
        labels: (data.labels || []).slice(),
        series: normalizeSeries(data.series, multi, distributed)
    };
    const inputLabelCount = normalized.labels.length;
    if ((0, utils_1.isArrayOfArrays)(normalized.series)) {
        labelCount = Math.max(inputLabelCount, ...normalized.series.map(series => series.length));
        normalized.series.forEach(series => {
            series.push(...(0, utils_1.times)(Math.max(0, labelCount - series.length)));
        });
    }
    else {
        labelCount = normalized.series.length;
    }
    normalized.labels.push(...(0, utils_1.times)(Math.max(0, labelCount - inputLabelCount), () => ''));
    if (reverse) {
        reverseData(normalized);
    }
    return normalized;
}
function reverseData(data) {
    data.labels?.reverse();
    data.series.reverse();
    for (const series of data.series) {
        if ((0, utils_1.safeHasProperty)(series, 'data')) {
            series.data.reverse();
        }
        else if (Array.isArray(series)) {
            series.reverse();
        }
    }
}
function normalizeMulti(value, multi) {
    let x;
    let y;
    if (typeof value !== 'object') {
        const num = (0, utils_1.getNumberOrUndefined)(value);
        if (multi === 'x') {
            x = num;
        }
        else {
            y = num;
        }
    }
    else {
        if ((0, utils_1.safeHasProperty)(value, 'x')) {
            x = (0, utils_1.getNumberOrUndefined)(value.x);
        }
        if ((0, utils_1.safeHasProperty)(value, 'y')) {
            y = (0, utils_1.getNumberOrUndefined)(value.y);
        }
    }
    if (x === undefined && y === undefined) {
        return undefined;
    }
    return { x, y };
}
function normalizePrimitive(value, multi) {
    if ((0, data_1.isDataHoleValue)(value)) {
        return undefined;
    }
    if (multi) {
        return normalizeMulti(value, multi);
    }
    return (0, utils_1.getNumberOrUndefined)(value);
}
function normalizeSingleSeries(series, multi) {
    if (!Array.isArray(series)) {
        return normalizeSingleSeries(series.data, multi);
    }
    return series.map(value => {
        if ((0, utils_1.safeHasProperty)(value, 'value')) {
            return normalizePrimitive(value.value, multi);
        }
        return normalizePrimitive(value, multi);
    });
}
function normalizeSeries(series, multi, distributed) {
    if ((0, data_1.isArrayOfSeries)(series)) {
        return series.map(_ => normalizeSingleSeries(_, multi));
    }
    const normalizedSeries = normalizeSingleSeries(series, multi);
    if (distributed) {
        return normalizedSeries.map(value => [value]);
    }
    return normalizedSeries;
}

},
21:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.splitIntoSegments = splitIntoSegments;
const data_1 = __require(2);
function splitIntoSegments(pathCoordinates, valueData, options) {
    const finalOptions = {
        increasingX: false,
        fillHoles: false,
        ...options
    };
    const segments = [];
    let hole = true;
    for (let i = 0; i < pathCoordinates.length; i += 2) {
        if ((0, data_1.getMultiValue)(valueData[i / 2].value) === undefined) {
            if (!finalOptions.fillHoles) {
                hole = true;
            }
        }
        else {
            if (finalOptions.increasingX &&
                i >= 2 &&
                pathCoordinates[i] <= pathCoordinates[i - 2]) {
                hole = true;
            }
            if (hole) {
                segments.push({
                    pathCoordinates: [],
                    valueData: []
                });
                hole = false;
            }
            segments[segments.length - 1].pathCoordinates.push(pathCoordinates[i], pathCoordinates[i + 1]);
            segments[segments.length - 1].valueData.push(valueData[i / 2]);
        }
    }
    return segments;
}

},
22:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.createSvg = createSvg;
exports.normalizePadding = normalizePadding;
exports.createChartRect = createChartRect;
exports.createGrid = createGrid;
exports.createGridBackground = createGridBackground;
exports.createLabel = createLabel;
const constants_1 = __require(10);
const Svg_1 = __require(23);
const lang_1 = __require(8);
function createSvg(container, width = '100%', height = '100%', className, viewBox) {
    if (!container) {
        throw new Error('Container element is not found');
    }
    Array.from(container.querySelectorAll('svg'))
        .filter(svg => svg.getAttributeNS(constants_1.namespaces.xmlns, 'ct'))
        .forEach(svg => container.removeChild(svg));
    const svg = new Svg_1.Svg('svg')
        .attr({
        width,
        height
    })
        .attr({
        style: `width: ${width}; height: ${height};`
    });
    if (className) {
        svg.addClass(className);
    }
    if (viewBox) {
        svg.attr({ viewBox: `0 0 ${viewBox.width} ${viewBox.height}` });
    }
    container.appendChild(svg.getNode());
    return svg;
}
function normalizePadding(padding) {
    return typeof padding === 'number'
        ? {
            top: padding,
            right: padding,
            bottom: padding,
            left: padding
        }
        : padding === undefined
            ? { top: 0, right: 0, bottom: 0, left: 0 }
            : {
                top: typeof padding.top === 'number' ? padding.top : 0,
                right: typeof padding.right === 'number' ? padding.right : 0,
                bottom: typeof padding.bottom === 'number' ? padding.bottom : 0,
                left: typeof padding.left === 'number' ? padding.left : 0
            };
}
function createChartRect(svg, options) {
    const hasAxis = Boolean(options.axisX || options.axisY);
    const yAxisOffset = options.axisY?.offset || 0;
    const xAxisOffset = options.axisX?.offset || 0;
    const yAxisPosition = options.axisY?.position;
    const xAxisPosition = options.axisX?.position;
    let width = options.viewBox?.width || svg.width() || (0, lang_1.quantity)(options.width).value || 0;
    let height = options.viewBox?.height ||
        svg.height() ||
        (0, lang_1.quantity)(options.height).value ||
        0;
    const normalizedPadding = normalizePadding(options.chartPadding);
    width = Math.max(width, yAxisOffset + normalizedPadding.left + normalizedPadding.right);
    height = Math.max(height, xAxisOffset + normalizedPadding.top + normalizedPadding.bottom);
    const chartRect = {
        x1: 0,
        x2: 0,
        y1: 0,
        y2: 0,
        padding: normalizedPadding,
        width() {
            return this.x2 - this.x1;
        },
        height() {
            return this.y1 - this.y2;
        }
    };
    if (hasAxis) {
        if (xAxisPosition === 'start') {
            chartRect.y2 = normalizedPadding.top + xAxisOffset;
            chartRect.y1 = Math.max(height - normalizedPadding.bottom, chartRect.y2 + 1);
        }
        else {
            chartRect.y2 = normalizedPadding.top;
            chartRect.y1 = Math.max(height - normalizedPadding.bottom - xAxisOffset, chartRect.y2 + 1);
        }
        if (yAxisPosition === 'start') {
            chartRect.x1 = normalizedPadding.left + yAxisOffset;
            chartRect.x2 = Math.max(width - normalizedPadding.right, chartRect.x1 + 1);
        }
        else {
            chartRect.x1 = normalizedPadding.left;
            chartRect.x2 = Math.max(width - normalizedPadding.right - yAxisOffset, chartRect.x1 + 1);
        }
    }
    else {
        chartRect.x1 = normalizedPadding.left;
        chartRect.x2 = Math.max(width - normalizedPadding.right, chartRect.x1 + 1);
        chartRect.y2 = normalizedPadding.top;
        chartRect.y1 = Math.max(height - normalizedPadding.bottom, chartRect.y2 + 1);
    }
    return chartRect;
}
function createGrid(position, index, axis, offset, length, group, classes, eventEmitter) {
    const positionalData = {
        [`${axis.units.pos}1`]: position,
        [`${axis.units.pos}2`]: position,
        [`${axis.counterUnits.pos}1`]: offset,
        [`${axis.counterUnits.pos}2`]: offset + length
    };
    const gridElement = group.elem('line', positionalData, classes.join(' '));
    eventEmitter.emit('draw', {
        type: 'grid',
        axis,
        index,
        group,
        element: gridElement,
        ...positionalData
    });
}
function createGridBackground(gridGroup, chartRect, className, eventEmitter) {
    const gridBackground = gridGroup.elem('rect', {
        x: chartRect.x1,
        y: chartRect.y2,
        width: chartRect.width(),
        height: chartRect.height()
    }, className, true);
    eventEmitter.emit('draw', {
        type: 'gridBackground',
        group: gridGroup,
        element: gridBackground
    });
}
function createLabel(position, length, index, label, axis, axisOffset, labelOffset, group, classes, eventEmitter) {
    const positionalData = {
        [axis.units.pos]: position + labelOffset[axis.units.pos],
        [axis.counterUnits.pos]: labelOffset[axis.counterUnits.pos],
        [axis.units.len]: length,
        [axis.counterUnits.len]: Math.max(0, axisOffset - 10)
    };
    const stepLength = Math.round(positionalData[axis.units.len]);
    const stepCounterLength = Math.round(positionalData[axis.counterUnits.len]);
    const content = group.getNode().ownerDocument.createElement('span');
    content.className = classes.join(' ');
    content.style[axis.units.len] = stepLength + 'px';
    content.style[axis.counterUnits.len] = stepCounterLength + 'px';
    content.textContent = String(label);
    const labelElement = group.foreignObject(content, {
        style: 'overflow: visible;',
        ...positionalData
    });
    eventEmitter.emit('draw', {
        type: 'label',
        axis,
        index,
        group,
        element: labelElement,
        text: label,
        ...positionalData
    });
}

},
23:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Svg = void 0;
const constants_1 = __require(10);
const style_1 = __require(24);
const SvgList_1 = __require(25);
const animation_1 = __require(26);
class Svg {
    constructor(name, attributes, className, parent, insertFirst = false) {
        if (typeof name !== 'string') {
            this._node = name;
        }
        else {
            this._node = (parent?._node.ownerDocument ?? document).createElementNS(constants_1.namespaces.svg, name);
            if (name === 'svg') {
                this.attr({
                    'xmlns:ct': constants_1.namespaces.ct
                });
            }
        }
        if (attributes) {
            this.attr(attributes);
        }
        if (className) {
            this.addClass(className);
        }
        if (parent) {
            if (insertFirst && parent._node.firstChild) {
                parent._node.insertBefore(this._node, parent._node.firstChild);
            }
            else {
                parent._node.appendChild(this._node);
            }
        }
    }
    attr(attributes, ns) {
        if (typeof attributes === 'string') {
            if (ns) {
                return this._node.getAttributeNS(ns, attributes);
            }
            else {
                return this._node.getAttribute(attributes);
            }
        }
        Object.keys(attributes).forEach(key => {
            if (attributes[key] === undefined) {
                return;
            }
            if (key === 'style') {
                (0, style_1.setStyle)(this._node, String(attributes[key]));
            }
            else if (key.indexOf(':') !== -1) {
                const namespacedAttribute = key.split(':');
                this._node.setAttributeNS(constants_1.namespaces[namespacedAttribute[0]], key, String(attributes[key]));
            }
            else {
                this._node.setAttribute(key, String(attributes[key]));
            }
        });
        return this;
    }
    elem(name, attributes, className, insertFirst = false) {
        return new Svg(name, attributes, className, this, insertFirst);
    }
    parent() {
        const parent = this._node.parentNode;
        return parent?.nodeType === 1 && parent.namespaceURI === constants_1.namespaces.svg
            ? new Svg(parent)
            : null;
    }
    root() {
        let node = this._node;
        while (node.nodeName !== 'svg') {
            if (node.parentElement) {
                node = node.parentElement;
            }
            else {
                break;
            }
        }
        return new Svg(node);
    }
    querySelector(selector) {
        const foundNode = this._node.querySelector(selector);
        return foundNode ? new Svg(foundNode) : null;
    }
    querySelectorAll(selector) {
        const foundNodes = this._node.querySelectorAll(selector);
        return new SvgList_1.SvgList(foundNodes);
    }
    getNode() {
        return this._node;
    }
    foreignObject(content, attributes, className, insertFirst = false) {
        let contentNode;
        if (typeof content === 'string') {
            const container = this._node.ownerDocument.createElement('div');
            container.innerHTML = content;
            contentNode = container.firstChild;
        }
        else {
            contentNode = content;
        }
        const fnObj = this.elem('foreignObject', attributes, className, insertFirst);
        fnObj._node.appendChild(contentNode);
        return fnObj;
    }
    text(t) {
        this._node.appendChild(this._node.ownerDocument.createTextNode(t));
        return this;
    }
    empty() {
        while (this._node.firstChild) {
            this._node.removeChild(this._node.firstChild);
        }
        return this;
    }
    remove() {
        const parent = this.parent();
        this._node.parentNode?.removeChild(this._node);
        return parent;
    }
    replace(newElement) {
        this._node.parentNode?.replaceChild(newElement._node, this._node);
        return newElement;
    }
    append(element, insertFirst = false) {
        if (insertFirst && this._node.firstChild) {
            this._node.insertBefore(element._node, this._node.firstChild);
        }
        else {
            this._node.appendChild(element._node);
        }
        return this;
    }
    classes() {
        const classNames = this._node.getAttribute('class');
        return classNames ? classNames.trim().split(/\s+/) : [];
    }
    addClass(names) {
        this._node.setAttribute('class', this.classes()
            .concat(names.trim().split(/\s+/))
            .filter(function (elem, pos, self) {
            return self.indexOf(elem) === pos;
        })
            .join(' '));
        return this;
    }
    removeClass(names) {
        const removedClasses = names.trim().split(/\s+/);
        this._node.setAttribute('class', this.classes()
            .filter(name => removedClasses.indexOf(name) === -1)
            .join(' '));
        return this;
    }
    removeAllClasses() {
        this._node.setAttribute('class', '');
        return this;
    }
    height() {
        return this._node.clientHeight;
    }
    width() {
        return this._node.clientWidth;
    }
    animate(animations, guided = true, eventEmitter) {
        const emitter = eventEmitter ?? (0, animation_1.animationEmitterOf)(this._node);
        Object.keys(animations).forEach(attribute => {
            const attributeAnimation = animations[attribute];
            if (Array.isArray(attributeAnimation)) {
                attributeAnimation.forEach(animationDefinition => (0, animation_1.createAnimation)(this, attribute, animationDefinition, false, emitter));
            }
            else {
                (0, animation_1.createAnimation)(this, attribute, attributeAnimation, guided, emitter);
            }
        });
        return this;
    }
}
exports.Svg = Svg;
Svg.Easing = animation_1.easings;

},
24:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.setStyle = setStyle;
function setStyle(element, value) {
    const { style } = element;
    if (style) {
        style.cssText = value;
    }
    else {
        element.setAttribute('style', value);
    }
}

},
25:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.SvgList = void 0;
const Svg_1 = __require(23);
class SvgList {
    constructor(nodeList) {
        this.svgElements = [];
        for (let i = 0; i < nodeList.length; i++) {
            this.svgElements.push(new Svg_1.Svg(nodeList[i]));
        }
    }
    call(method, args) {
        this.svgElements.forEach(element => Reflect.apply(element[method], element, args));
        return this;
    }
    attr(...args) {
        return this.call('attr', args);
    }
    elem(...args) {
        return this.call('elem', args);
    }
    root(...args) {
        return this.call('root', args);
    }
    getNode(...args) {
        return this.call('getNode', args);
    }
    foreignObject(...args) {
        return this.call('foreignObject', args);
    }
    text(...args) {
        return this.call('text', args);
    }
    empty(...args) {
        return this.call('empty', args);
    }
    remove(...args) {
        return this.call('remove', args);
    }
    addClass(...args) {
        return this.call('addClass', args);
    }
    removeClass(...args) {
        return this.call('removeClass', args);
    }
    removeAllClasses(...args) {
        return this.call('removeAllClasses', args);
    }
    animate(...args) {
        return this.call('animate', args);
    }
}
exports.SvgList = SvgList;

},
26:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ANIMATION_EMITTER = exports.easings = void 0;
exports.keySplinesOf = keySplinesOf;
exports.sampleEasing = sampleEasing;
exports.animationEmitterOf = animationEmitterOf;
exports.createAnimation = createAnimation;
const lang_1 = __require(8);
exports.easings = {
    easeInSine: [0.47, 0, 0.745, 0.715],
    easeOutSine: [0.39, 0.575, 0.565, 1],
    easeInOutSine: [0.445, 0.05, 0.55, 0.95],
    easeInQuad: [0.55, 0.085, 0.68, 0.53],
    easeOutQuad: [0.25, 0.46, 0.45, 0.94],
    easeInOutQuad: [0.455, 0.03, 0.515, 0.955],
    easeInCubic: [0.55, 0.055, 0.675, 0.19],
    easeOutCubic: [0.215, 0.61, 0.355, 1],
    easeInOutCubic: [0.645, 0.045, 0.355, 1],
    easeInQuart: [0.895, 0.03, 0.685, 0.22],
    easeOutQuart: [0.165, 0.84, 0.44, 1],
    easeInOutQuart: [0.77, 0, 0.175, 1],
    easeInQuint: [0.755, 0.05, 0.855, 0.06],
    easeOutQuint: [0.23, 1, 0.32, 1],
    easeInOutQuint: [0.86, 0, 0.07, 1],
    easeInExpo: [0.95, 0.05, 0.795, 0.035],
    easeOutExpo: [0.19, 1, 0.22, 1],
    easeInOutExpo: [1, 0, 0, 1],
    easeInCirc: [0.6, 0.04, 0.98, 0.335],
    easeOutCirc: [0.075, 0.82, 0.165, 1],
    easeInOutCirc: [0.785, 0.135, 0.15, 0.86],
    easeInBack: [0.6, -0.28, 0.735, 0.045],
    easeOutBack: [0.175, 0.885, 0.32, 1.275],
    easeInOutBack: [0.68, -0.55, 0.265, 1.55]
};
const CSS_EASINGS = {
    linear: [0, 0, 1, 1],
    ease: [0.25, 0.1, 0.25, 1],
    'ease-in': [0.42, 0, 1, 1],
    'ease-out': [0, 0, 0.58, 1],
    'ease-in-out': [0.42, 0, 0.58, 1]
};
const NUMBER = /-?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi;
function curveOf(easing) {
    const css = easing.trim();
    if (CSS_EASINGS[css]) {
        return CSS_EASINGS[css];
    }
    if (exports.easings[css]) {
        return exports.easings[css];
    }
    const numbers = css.startsWith('cubic-bezier(') ? css.match(NUMBER) : null;
    return numbers?.length === 4 ? numbers.map(Number) : undefined;
}
function bezier([x1, y1, x2, y2]) {
    const at = (a, b, t) => 3 * a * t * (1 - t) ** 2 + 3 * b * t ** 2 * (1 - t) + t ** 3;
    return (time) => {
        let low = 0;
        let high = 1;
        let t = time;
        for (let i = 0; i < 30; i++) {
            const x = at(x1, x2, t);
            if (Math.abs(x - time) < 1e-6) {
                break;
            }
            if (x < time) {
                low = t;
            }
            else {
                high = t;
            }
            t = (low + high) / 2;
        }
        return at(y1, y2, t);
    };
}
function steps(css) {
    const count = Math.max(1, Math.round(Number(css.match(NUMBER)?.[0] ?? 1)));
    const position = css.match(/(jump-)?(start|end|none|both)\s*\)/)?.[2] ?? 'end';
    const jumps = position === 'none' ? count - 1 : position === 'both' ? count + 1 : count;
    const offset = position === 'start' || position === 'both' ? 1 : 0;
    return (time) => Math.min(1, (Math.min(Math.floor(time * count), count - 1) + offset) /
        Math.max(1, jumps));
}
function linearStops(css) {
    const stops = css
        .slice(css.indexOf('(') + 1, css.lastIndexOf(')'))
        .split(',')
        .map(stop => stop.trim().split(/\s+/).map(parseFloat));
    const ys = stops.map(([value]) => value);
    const xs = stops.map(([, at], index) => at === undefined || Number.isNaN(at)
        ? index / Math.max(1, stops.length - 1)
        : at / 100);
    return (time) => {
        let i = 1;
        while (i < xs.length - 1 && time > xs[i]) {
            i++;
        }
        const span = xs[i] - xs[i - 1] || 1;
        return ys[i - 1] + ((ys[i] - ys[i - 1]) * (time - xs[i - 1])) / span;
    };
}
function easingFunction(easing) {
    if (typeof easing !== 'string') {
        return bezier(easing);
    }
    const css = easing.trim();
    if (css.startsWith('steps(')) {
        return steps(css);
    }
    if (css.startsWith('linear(')) {
        return linearStops(css);
    }
    return bezier(curveOf(css) ?? CSS_EASINGS.ease);
}
function keySplinesOf(easing) {
    const curve = typeof easing === 'string' ? curveOf(easing) : easing;
    return curve?.length === 4 && curve.every(value => value >= 0 && value <= 1)
        ? curve.join(' ')
        : undefined;
}
function sampleEasing(easing, duration) {
    const count = duration > 600 ? Math.min(40, Math.max(12, Math.round(duration / 50))) : 12;
    const at = easingFunction(easing);
    return Array.from({ length: count }, (_, index) => {
        const time = index / (count - 1);
        return index === 0 ? 0 : index === count - 1 ? 1 : at(time);
    });
}
function between(from, to, progress) {
    const fromNumbers = from.match(NUMBER) ?? [];
    const toNumbers = to.match(NUMBER) ?? [];
    if (fromNumbers.length !== toNumbers.length ||
        from.replace(NUMBER, '#') !== to.replace(NUMBER, '#')) {
        return progress < 0.5 ? from : to;
    }
    let index = 0;
    return to.replace(NUMBER, () => {
        const start = Number(fromNumbers[index]);
        const end = Number(toNumbers[index++]);
        return String(+(start + (end - start) * progress).toFixed(4));
    });
}
exports.ANIMATION_EMITTER = Symbol.for('chartist.animationEmitter');
function animationEmitterOf(node) {
    for (let current = node; current; current = current.parentElement) {
        const emitter = current[exports.ANIMATION_EMITTER];
        if (emitter) {
            return emitter;
        }
    }
    return undefined;
}
function createAnimation(element, attribute, animationDefinition, createGuided = false, eventEmitter) {
    const { easing, ...def } = animationDefinition;
    const attributeProperties = {};
    let animationEasing;
    let timeout;
    if (easing) {
        animationEasing = Array.isArray(easing)
            ? easing
            : (exports.easings[easing] ?? easing);
    }
    def.begin = (0, lang_1.ensureUnit)(def.begin, 'ms');
    def.dur = (0, lang_1.ensureUnit)(def.dur, 'ms');
    if (animationEasing) {
        const keySplines = keySplinesOf(animationEasing);
        if (keySplines) {
            def.calcMode = 'spline';
            def.keySplines = keySplines;
            def.keyTimes = '0;1';
        }
        else if (def.from !== undefined && def.to !== undefined) {
            const duration = (0, lang_1.quantity)(def.dur);
            const progress = sampleEasing(animationEasing, duration.unit === 's' ? duration.value * 1000 : duration.value);
            def.calcMode = String(animationEasing).trim().startsWith('steps(')
                ? 'discrete'
                : 'linear';
            def.values = progress
                .map(at => between(String(def.from), String(def.to), at))
                .join(';');
            def.keyTimes = progress
                .map((_, index) => +(index / (progress.length - 1)).toFixed(4))
                .join(';');
        }
    }
    if (createGuided) {
        def.fill = 'freeze';
        attributeProperties[attribute] = def.from;
        element.attr(attributeProperties);
        const begin = (0, lang_1.quantity)(def.begin || 0);
        timeout = begin.unit === 's' ? begin.value * 1000 : begin.value;
        def.begin = 'indefinite';
    }
    const animate = element.elem('animate', {
        attributeName: attribute,
        ...def
    });
    if (createGuided) {
        setTimeout(() => {
            try {
                animate._node.beginElement();
            }
            catch (err) {
                attributeProperties[attribute] = def.to;
                element.attr(attributeProperties);
                animate.remove();
            }
        }, timeout);
    }
    const animateNode = animate.getNode();
    if (eventEmitter) {
        animateNode.addEventListener('beginEvent', () => eventEmitter.emit('animationBegin', {
            element: element,
            animate: animateNode,
            params: animationDefinition
        }));
    }
    animateNode.addEventListener('endEvent', () => {
        if (eventEmitter) {
            eventEmitter.emit('animationEnd', {
                element: element,
                animate: animateNode,
                params: animationDefinition
            });
        }
        if (createGuided) {
            attributeProperties[attribute] = def.to;
            element.attr(attributeProperties);
            animate.remove();
        }
    });
}

},
27:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.optionsProvider = optionsProvider;
const utils_1 = __require(3);
function optionsProvider(options, responsiveOptions, eventEmitter) {
    let currentOptions;
    const mediaQueryListeners = [];
    function updateCurrentOptions(mediaEvent) {
        const previousOptions = currentOptions;
        currentOptions = (0, utils_1.extend)({}, options);
        if (responsiveOptions) {
            responsiveOptions.forEach(responsiveOption => {
                const mql = window.matchMedia(responsiveOption[0]);
                if (mql.matches) {
                    currentOptions = (0, utils_1.extend)({}, currentOptions, responsiveOption[1]);
                }
            });
        }
        if (eventEmitter && mediaEvent) {
            eventEmitter.emit('optionsChanged', {
                previousOptions,
                currentOptions
            });
        }
    }
    function removeMediaQueryListeners() {
        mediaQueryListeners.forEach(mql => mql.removeEventListener('change', updateCurrentOptions));
    }
    if (!window.matchMedia) {
        throw new Error("window.matchMedia not found! Make sure you're using a polyfill.");
    }
    else if (responsiveOptions) {
        responsiveOptions.forEach(responsiveOption => {
            const mql = window.matchMedia(responsiveOption[0]);
            mql.addEventListener('change', updateCurrentOptions);
            mediaQueryListeners.push(mql);
        });
    }
    updateCurrentOptions();
    return {
        removeMediaQueryListeners,
        getCurrentOptions() {
            return currentOptions;
        }
    };
}

},
28:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });

},
29:function(module,exports){
"use strict";
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __exportStar = (this && this.__exportStar) || function(m, exports) {
    for (var p in m) if (p !== "default" && !Object.prototype.hasOwnProperty.call(exports, p)) __createBinding(exports, m, p);
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.sampleEasing = exports.keySplinesOf = exports.easings = void 0;
var animation_1 = __require(26);
Object.defineProperty(exports, "easings", { enumerable: true, get: function () { return animation_1.easings; } });
Object.defineProperty(exports, "keySplinesOf", { enumerable: true, get: function () { return animation_1.keySplinesOf; } });
Object.defineProperty(exports, "sampleEasing", { enumerable: true, get: function () { return animation_1.sampleEasing; } });
__exportStar(__require(23), exports);
__exportStar(__require(30), exports);
__exportStar(__require(25), exports);
__exportStar(__require(31), exports);

},
30:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.SvgPath = void 0;
const elementDescriptions = {
    m: ['x', 'y'],
    l: ['x', 'y'],
    h: ['x'],
    v: ['y'],
    c: ['x1', 'y1', 'x2', 'y2', 'x', 'y'],
    s: ['x2', 'y2', 'x', 'y'],
    q: ['x1', 'y1', 'x', 'y'],
    t: ['x', 'y'],
    a: ['rx', 'ry', 'xAr', 'lAf', 'sf', 'x', 'y'],
    z: []
};
const scaleAxes = {
    x: 'x',
    x1: 'x',
    x2: 'x',
    rx: 'x',
    y: 'y',
    y1: 'y',
    y2: 'y',
    ry: 'y'
};
const translateAxes = {
    x: 'x',
    x1: 'x',
    x2: 'x',
    y: 'y',
    y1: 'y',
    y2: 'y'
};
const defaultOptions = {
    accuracy: 3
};
const commandPattern = /[MmZzLlHhVvCcSsQqTtAa]/y;
const numberPattern = /[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/y;
const flagPattern = /[01]/y;
const separatorPattern = /[\s,]*/y;
function parseCommands(path) {
    let index = 0;
    const read = (pattern) => {
        separatorPattern.lastIndex = index;
        separatorPattern.exec(path);
        pattern.lastIndex = separatorPattern.lastIndex;
        const match = pattern.exec(path);
        if (match) {
            index = pattern.lastIndex;
        }
        return match?.[0];
    };
    const fail = () => {
        throw new Error(`Invalid SVG path at position ${index}: "${path.slice(index, index + 20)}"`);
    };
    const commands = [];
    let command = read(commandPattern) ?? (path.trim() ? fail() : undefined);
    while (command) {
        const names = elementDescriptions[command.toLowerCase()];
        const params = {};
        for (const name of names) {
            const value = read(name === 'lAf' || name === 'sf' ? flagPattern : numberPattern);
            params[name] = value === undefined ? fail() : +value;
        }
        commands.push({ command, ...params });
        const next = read(commandPattern);
        if (next) {
            command = next;
            continue;
        }
        separatorPattern.lastIndex = index;
        separatorPattern.exec(path);
        index = separatorPattern.lastIndex;
        if (index >= path.length) {
            break;
        }
        if (names.length === 0) {
            fail();
        }
        numberPattern.lastIndex = index;
        if (!numberPattern.test(path)) {
            fail();
        }
        command = command === 'M' ? 'L' : command === 'm' ? 'l' : command;
    }
    return commands;
}
function element(command, params, pathElements, pos, relative, data) {
    const pathElement = {
        command: relative ? command.toLowerCase() : command.toUpperCase(),
        ...params,
        ...(data ? { data } : {})
    };
    pathElements.splice(pos, 0, pathElement);
}
function forEachParam(pathElements, cb) {
    pathElements.forEach((pathElement, pathElementIndex) => {
        elementDescriptions[pathElement.command.toLowerCase()].forEach((paramName, paramIndex) => {
            cb(pathElement, paramName, pathElementIndex, paramIndex, pathElements);
        });
    });
}
class SvgPath {
    static join(paths, close = false, options) {
        const joinedPath = new SvgPath(close, options);
        for (let i = 0; i < paths.length; i++) {
            const path = paths[i];
            for (let j = 0; j < path.pathElements.length; j++) {
                joinedPath.pathElements.push({ ...path.pathElements[j] });
            }
        }
        joinedPath.pos = joinedPath.pathElements.length;
        return joinedPath;
    }
    constructor(close = false, options) {
        this.close = close;
        this.pathElements = [];
        this.pos = 0;
        this.options = { ...defaultOptions, ...options };
    }
    position(pos) {
        if (pos !== undefined) {
            this.pos = Math.max(0, Math.min(this.pathElements.length, pos));
            return this;
        }
        else {
            return this.pos;
        }
    }
    remove(count) {
        this.pathElements.splice(this.pos, count);
        return this;
    }
    move(x, y, relative = false, data) {
        element('M', {
            x: +x,
            y: +y
        }, this.pathElements, this.pos++, relative, data);
        return this;
    }
    line(x, y, relative = false, data) {
        element('L', {
            x: +x,
            y: +y
        }, this.pathElements, this.pos++, relative, data);
        return this;
    }
    curve(x1, y1, x2, y2, x, y, relative = false, data) {
        element('C', {
            x1: +x1,
            y1: +y1,
            x2: +x2,
            y2: +y2,
            x: +x,
            y: +y
        }, this.pathElements, this.pos++, relative, data);
        return this;
    }
    arc(rx, ry, xAr, lAf, sf, x, y, relative = false, data) {
        element('A', {
            rx,
            ry,
            xAr,
            lAf,
            sf,
            x,
            y
        }, this.pathElements, this.pos++, relative, data);
        return this;
    }
    parse(path) {
        const elements = parseCommands(path);
        if (elements.at(-1)?.command.toUpperCase() === 'Z') {
            elements.pop();
        }
        this.pathElements.splice(this.pos, 0, ...elements);
        this.pos += elements.length;
        return this;
    }
    stringify() {
        const { accuracy } = this.options;
        const accuracyMultiplier = Math.pow(10, accuracy || 0);
        return (this.pathElements.reduce((path, pathElement) => {
            const params = elementDescriptions[pathElement.command.toLowerCase()].map(paramName => {
                const value = pathElement[paramName];
                return typeof accuracy === 'number'
                    ? Math.round(value * accuracyMultiplier) / accuracyMultiplier
                    : value;
            });
            return path + pathElement.command + params.join(',');
        }, '') + (this.close ? 'Z' : ''));
    }
    scale(x, y) {
        forEachParam(this.pathElements, (pathElement, paramName) => {
            const axis = scaleAxes[paramName];
            if (axis) {
                pathElement[paramName] *= axis === 'x' ? x : y;
            }
        });
        return this;
    }
    translate(x, y) {
        forEachParam(this.pathElements, (pathElement, paramName) => {
            const axis = translateAxes[paramName];
            if (axis) {
                pathElement[paramName] += axis === 'x' ? x : y;
            }
        });
        return this;
    }
    transform(transformFnc) {
        forEachParam(this.pathElements, (pathElement, paramName, pathElementIndex, paramIndex, pathElements) => {
            const transformed = transformFnc(pathElement, paramName, pathElementIndex, paramIndex, pathElements);
            if (transformed || transformed === 0) {
                pathElement[paramName] = transformed;
            }
        });
        return this;
    }
    clone(close = false) {
        const clone = new SvgPath(close || this.close);
        clone.pos = this.pos;
        clone.pathElements = this.pathElements
            .slice()
            .map(pathElement => ({ ...pathElement }));
        clone.options = { ...this.options };
        return clone;
    }
    splitByCommand(command) {
        const letter = command.toUpperCase();
        const pieces = [[]];
        this.pathElements.forEach(pathElement => {
            if (pathElement.command.toUpperCase() === letter &&
                pieces[pieces.length - 1].length !== 0) {
                pieces.push([]);
            }
            pieces[pieces.length - 1].push({ ...pathElement });
        });
        return pieces.map((pathElements, index) => {
            const piece = new SvgPath(this.close && index === pieces.length - 1, this.options);
            piece.pathElements = pathElements;
            piece.pos = pathElements.length;
            return piece;
        });
    }
}
exports.SvgPath = SvgPath;

},
31:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });

},
32:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.none = none;
const core_1 = __require(14);
const svg_1 = __require(29);
function none(options) {
    const finalOptions = {
        fillHoles: false,
        ...options
    };
    return function noneInterpolation(pathCoordinates, valueData) {
        const path = new svg_1.SvgPath();
        let hole = true;
        for (let i = 0; i < pathCoordinates.length; i += 2) {
            const currX = pathCoordinates[i];
            const currY = pathCoordinates[i + 1];
            const currData = valueData[i / 2];
            if ((0, core_1.getMultiValue)(currData.value) !== undefined) {
                if (hole) {
                    path.move(currX, currY, false, currData);
                }
                else {
                    path.line(currX, currY, false, currData);
                }
                hole = false;
            }
            else if (!finalOptions.fillHoles) {
                hole = true;
            }
        }
        return path;
    };
}

},
33:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.presetAxes = presetAxes;
exports.cartesianAxes = cartesianAxes;
const normalize_1 = __require(20);
const axis_1 = __require(34);
const legacy_1 = __require(35);
function bindLayers(definitions, layers, data) {
    const firstOf = (dimension) => definitions.find(d => (0, axis_1.directionOf)(d.side) === dimension)?.id;
    const ids = new Set(definitions.map(d => d.id));
    return layers.map(layer => {
        for (const id of [layer.axes?.x, layer.axes?.y]) {
            if (id !== undefined && !ids.has(id)) {
                throw new Error(`Chartist: unknown axis "${id}" in layer "${layer.type}"`);
            }
        }
        const series = layer.series?.map(selector => {
            const index = typeof selector === 'number'
                ? selector
                : data.series.findIndex(s => s.name === selector);
            if (index < 0 || index >= data.series.length) {
                throw new Error(`Chartist: unknown series ${JSON.stringify(selector)} in layer "${layer.type}"`);
            }
            return index;
        });
        return {
            x: layer.axes?.x ?? firstOf('x'),
            y: layer.axes?.y ?? firstOf('y'),
            series
        };
    });
}
function boundSeries(bindings, seriesCount) {
    const all = Array.from({ length: seriesCount }, (_, i) => i);
    const bound = new Map();
    for (const binding of bindings) {
        if (binding.series?.length === 0) {
            continue;
        }
        for (const id of [binding.x, binding.y]) {
            if (id === undefined) {
                continue;
            }
            const set = bound.get(id) ?? new Set();
            (binding.series ?? all).forEach(i => set.add(i));
            bound.set(id, set);
        }
    }
    return new Map([...bound].map(([id, set]) => [id, [...set].sort((a, b) => a - b)]));
}
function normalizeForAxes(data, reverse = false, normalize = {}) {
    const raw = {
        labels: data.labels,
        series: data.series.map(series => ({
            name: series.name,
            className: series.className,
            meta: series.meta,
            data: series.values
        }))
    };
    const input = data.flat
        ? {
            labels: data.labels,
            series: data.series[0].values
        }
        : raw;
    const normalized = (0, normalize_1.normalizeData)(input, reverse, normalize.multi ?? true, normalize.distributed);
    return {
        labels: normalized.labels,
        series: normalized.series
    };
}
function layerExtents(definitions, layers, bindings, data, normalized) {
    const firstOf = (dimension) => definitions.find(d => (0, axis_1.directionOf)(d.side) === dimension)?.id;
    const merged = new Map();
    layers.forEach((layer, index) => {
        if (!layer.extent) {
            return;
        }
        const binding = bindings[index] ?? {};
        const selection = data.flat ? undefined : binding.series;
        const axes = { x: binding.x ?? firstOf('x'), y: binding.y ?? firstOf('y') };
        const transformOf = (id) => definitions.find(d => d.id === id)?.type
            ?.transform;
        const reported = layer.extent({
            normalized: selection
                ? { ...normalized, series: selection.map(i => normalized.series[i]) }
                : normalized,
            axes,
            transforms: { x: transformOf(axes.x), y: transformOf(axes.y) }
        });
        for (const [id, extent] of Object.entries(reported ?? {})) {
            const current = merged.get(id);
            merged.set(id, current
                ? {
                    low: Math.min(current.low, extent.low),
                    high: Math.max(current.high, extent.high)
                }
                : extent);
        }
    });
    return merged;
}
function createAxis(definition, inset, series, normalized, area, extent) {
    const { type, id, side, ...options } = definition;
    const factory = (0, legacy_1.isLegacyAxisClass)(type) ? (0, legacy_1.legacyAxis)(type) : type;
    const axis = factory.create({
        dimension: (0, axis_1.directionOf)(side),
        series,
        labels: normalized.labels,
        area,
        options,
        ...(extent && { extent })
    });
    return { ...axis, id, side, inset, options };
}
function presetAxes(config, boundOf) {
    const definitions = (0, axis_1.definitionsOf)(config);
    const insets = (0, axis_1.insetsOf)(definitions);
    return {
        config,
        definitions,
        area: (width, height, padding) => (0, axis_1.axisArea)(width, height, padding, definitions),
        create(data, area, bindings, layers) {
            const bound = bindings && boundOf?.(bindings, data.series.length);
            const normalized = normalizeForAxes(data, config.reverseData, config.normalize);
            const extents = layers
                ? layerExtents(definitions, layers, bindings ?? [], data, normalized)
                : undefined;
            const allSeries = normalized.series;
            const all = definitions.map((definition, index) => {
                const indexes = bound?.get(definition.id);
                const series = indexes && !data.flat ? indexes.map(i => allSeries[i]) : allSeries;
                return createAxis(definition, insets[index], series, normalized, area, extents?.get(definition.id));
            });
            return {
                normalized,
                axes: {
                    x: all.find(axis => axis.dimension === 'x'),
                    y: all.find(axis => axis.dimension === 'y'),
                    all
                }
            };
        }
    };
}
function cartesianAxes(input, extra = {}) {
    const withOffset = (setup, dimension) => ({ ...setup, offset: setup.offset ?? (dimension === 'x' ? 30 : 40) });
    const given = Array.isArray(input)
        ? { ...extra, axes: input }
        : { ...extra, ...input };
    const config = given.axes
        ? {
            ...given,
            axes: given.axes.map(definition => withOffset(definition, (0, axis_1.directionOf)(definition.side)))
        }
        : {
            ...given,
            x: given.x && withOffset(given.x, 'x'),
            y: given.y && withOffset(given.y, 'y')
        };
    const axes = presetAxes(config, boundSeries);
    const ids = new Set();
    for (const { id } of axes.definitions) {
        if (ids.has(id)) {
            throw new Error(`Chartist: the axis id "${id}" is used twice`);
        }
        ids.add(id);
    }
    return {
        ...axes,
        bind: (layers, data) => bindLayers(axes.definitions, layers, data)
    };
}

},
34:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.directionOf = void 0;
exports.definitionsOf = definitionsOf;
exports.insetsOf = insetsOf;
exports.axisLength = axisLength;
exports.axisArea = axisArea;
const directionOf = (side) => side === 'top' || side === 'bottom' ? 'x' : 'y';
exports.directionOf = directionOf;
function definitionsOf(config) {
    if (config.axes) {
        return config.axes;
    }
    const definitions = [];
    if (config.x) {
        definitions.push({
            ...config.x,
            id: 'x',
            side: config.x.position === 'start' ? 'top' : 'bottom'
        });
    }
    if (config.y) {
        definitions.push({
            ...config.y,
            id: 'y',
            side: config.y.position === 'end' ? 'right' : 'left'
        });
    }
    return definitions;
}
function insetsOf(definitions) {
    const sums = {
        top: 0,
        bottom: 0,
        left: 0,
        right: 0
    };
    return definitions.map(definition => {
        const inset = sums[definition.side];
        sums[definition.side] += definition.offset || 0;
        return inset;
    });
}
function axisLength(dimension, area) {
    return dimension === 'x' ? area.x2 - area.x1 : area.y1 - area.y2;
}
function axisArea(width, height, padding, axes) {
    const definitions = Array.isArray(axes)
        ? axes
        : definitionsOf(axes);
    const sum = {
        top: 0,
        bottom: 0,
        left: 0,
        right: 0
    };
    for (const definition of definitions) {
        sum[definition.side] += definition.offset || 0;
    }
    const w = Math.max(width, sum.left + sum.right + padding.left + padding.right);
    const h = Math.max(height, sum.top + sum.bottom + padding.top + padding.bottom);
    const y2 = padding.top + sum.top;
    const y1 = Math.max(h - padding.bottom - sum.bottom, y2 + 1);
    const x1 = padding.left + sum.left;
    const x2 = Math.max(w - padding.right - sum.right, x1 + 1);
    return {
        width: w,
        height: h,
        area: { x1, y1, x2, y2, width: x2 - x1, height: y1 - y2 }
    };
}

},
35:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.isLegacyAxisClass = isLegacyAxisClass;
exports.legacyAxis = legacyAxis;
const Axis_1 = __require(36);
const highLow_1 = __require(18);
const axis_1 = __require(34);
function isLegacyAxisClass(type) {
    return (typeof type === 'function' &&
        typeof type.prototype
            ?.projectValue === 'function');
}
function legacyAxis(type) {
    return {
        kind: 'legacy',
        create({ dimension, series, area, options, extent }) {
            const chartRect = {
                x1: area.x1,
                x2: area.x2,
                y1: area.y1,
                y2: area.y2,
                padding: { top: 0, right: 0, bottom: 0, left: 0 },
                width: () => area.x2 - area.x1,
                height: () => area.y1 - area.y2
            };
            const legacyOptions = extent && !options.highLow
                ? {
                    ...options,
                    highLow: (0, highLow_1.getHighLow)(series, options, dimension, extent)
                }
                : options;
            const instance = new type(Axis_1.axisUnits[dimension], series, chartRect, legacyOptions);
            return {
                dimension,
                kind: typeof instance.stretch === 'boolean' ? 'step' : 'legacy',
                stretch: instance.stretch,
                step: instance.stepLength,
                ticks: instance.ticks,
                range: instance.range,
                length: (0, axis_1.axisLength)(dimension, area),
                project: (value, index, values) => instance.projectValue(value, index, values)
            };
        }
    };
}

},
36:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Axis = exports.axisUnits = void 0;
const utils_1 = __require(3);
const core_1 = __require(14);
exports.axisUnits = {
    x: {
        pos: 'x',
        len: 'width',
        dir: 'horizontal',
        rectStart: 'x1',
        rectEnd: 'x2',
        rectOffset: 'y2'
    },
    y: {
        pos: 'y',
        len: 'height',
        dir: 'vertical',
        rectStart: 'y2',
        rectEnd: 'y1',
        rectOffset: 'x1'
    }
};
class Axis {
    constructor(units, chartRect, ticks) {
        this.units = units;
        this.chartRect = chartRect;
        this.ticks = ticks;
        this.counterUnits = units === exports.axisUnits.x ? exports.axisUnits.y : exports.axisUnits.x;
        this.axisLength =
            chartRect[this.units.rectEnd] - chartRect[this.units.rectStart];
        this.gridOffset = chartRect[this.units.rectOffset];
    }
    createGridAndLabels(gridGroup, labelGroup, chartOptions, eventEmitter) {
        const axisOptions = this.units.pos === 'x' ? chartOptions.axisX : chartOptions.axisY;
        const projectedValues = this.ticks.map((tick, i) => this.projectValue(tick, i));
        const labelValues = this.ticks.map(axisOptions.labelInterpolationFnc);
        projectedValues.forEach((projectedValue, index) => {
            const labelValue = labelValues[index];
            const labelOffset = {
                x: 0,
                y: 0
            };
            let labelLength;
            if (index + 1 < projectedValues.length) {
                labelLength = projectedValues[index + 1] - projectedValue;
            }
            else {
                labelLength = Math.max(this.axisLength - projectedValue, this.axisLength / this.ticks.length);
            }
            if (labelValue !== '' && (0, utils_1.isFalseyButZero)(labelValue)) {
                return;
            }
            if (this.units.pos === 'x') {
                projectedValue = this.chartRect.x1 + projectedValue;
                labelOffset.x = chartOptions.axisX.labelOffset.x;
                if (chartOptions.axisX.position === 'start') {
                    labelOffset.y =
                        this.chartRect.padding.top + chartOptions.axisX.labelOffset.y + 5;
                }
                else {
                    labelOffset.y =
                        this.chartRect.y1 + chartOptions.axisX.labelOffset.y + 5;
                }
            }
            else {
                projectedValue = this.chartRect.y1 - projectedValue;
                labelOffset.y = chartOptions.axisY.labelOffset.y - labelLength;
                if (chartOptions.axisY.position === 'start') {
                    labelOffset.x =
                        this.chartRect.padding.left + chartOptions.axisY.labelOffset.x;
                }
                else {
                    labelOffset.x =
                        this.chartRect.x2 + chartOptions.axisY.labelOffset.x + 10;
                }
            }
            if (axisOptions.showGrid) {
                (0, core_1.createGrid)(projectedValue, index, this, this.gridOffset, this.chartRect[this.counterUnits.len](), gridGroup, [
                    chartOptions.classNames.grid,
                    chartOptions.classNames[this.units.dir]
                ], eventEmitter);
            }
            if (axisOptions.showLabel) {
                (0, core_1.createLabel)(projectedValue, labelLength, index, labelValue, this, axisOptions.offset, labelOffset, labelGroup, [
                    chartOptions.classNames.label,
                    chartOptions.classNames[this.units.dir],
                    axisOptions.position === 'start'
                        ? chartOptions.classNames[axisOptions.position]
                        : chartOptions.classNames.end
                ], eventEmitter);
            }
        });
    }
}
exports.Axis = Axis;

},
37:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.stepAxis = stepAxis;
exports.autoScaleAxis = autoScaleAxis;
exports.fixedScaleAxis = fixedScaleAxis;
const bounds_1 = __require(17);
const data_1 = __require(2);
const highLow_1 = __require(18);
const functional_1 = __require(6);
const axis_1 = __require(34);
const valueOf = (value, dimension) => Number((0, data_1.getMultiValue)(value, dimension));
function stepAxis() {
    return {
        kind: 'step',
        create({ dimension, area, labels, options }) {
            const ticks = options.ticks ?? [...labels];
            const length = (0, axis_1.axisLength)(dimension, area);
            const stepLength = length / Math.max(1, ticks.length - (options.stretch ? 1 : 0));
            return {
                dimension,
                kind: 'step',
                stretch: Boolean(options.stretch),
                step: stepLength,
                ticks,
                length,
                project: (_value, index = 0) => stepLength * index
            };
        }
    };
}
function autoScaleAxis() {
    return {
        kind: 'autoScale',
        create({ dimension, series, area, options, extent }) {
            const length = (0, axis_1.axisLength)(dimension, area);
            const highLow = options.highLow ||
                (0, highLow_1.getHighLow)(series, options, dimension, extent);
            const bounds = (0, bounds_1.getBounds)(length, highLow, options.scaleMinSpace || 20, options.onlyInteger);
            return {
                dimension,
                kind: 'autoScale',
                ticks: bounds.values,
                range: { min: bounds.min, max: bounds.max },
                length,
                project: value => (length * (valueOf(value, dimension) - bounds.min)) / bounds.range
            };
        }
    };
}
function fixedScaleAxis() {
    return {
        kind: 'fixedScale',
        create({ dimension, series, area, options, extent }) {
            const length = (0, axis_1.axisLength)(dimension, area);
            const highLow = options.highLow ||
                (0, highLow_1.getHighLow)(series, options, dimension, extent);
            const divisor = options.divisor || 1;
            const ticks = (options.ticks ||
                (0, functional_1.times)(divisor + 1, index => highLow.low + ((highLow.high - highLow.low) / divisor) * index)).sort((a, b) => Number(a) - Number(b));
            const range = { min: highLow.low, max: highLow.high };
            return {
                dimension,
                kind: 'fixedScale',
                ticks,
                range,
                length,
                project: value => (length * (valueOf(value, dimension) - range.min)) /
                    (range.max - range.min)
            };
        }
    };
}

},
38:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.lineDefaults = void 0;
const functional_1 = __require(6);
exports.lineDefaults = {
    axisX: {
        offset: 30,
        position: 'end',
        labelOffset: { x: 0, y: 0 },
        showLabel: true,
        showGrid: true,
        labelInterpolationFnc: functional_1.noop,
        type: undefined
    },
    axisY: {
        offset: 40,
        position: 'start',
        labelOffset: { x: 0, y: 0 },
        showLabel: true,
        showGrid: true,
        labelInterpolationFnc: functional_1.noop,
        type: undefined,
        scaleMinSpace: 20,
        onlyInteger: false
    },
    width: undefined,
    height: undefined,
    showLine: true,
    showPoint: true,
    showArea: false,
    areaBase: 0,
    lineSmooth: true,
    showGridBackground: false,
    low: undefined,
    high: undefined,
    chartPadding: { top: 15, right: 15, bottom: 5, left: 10 },
    fullWidth: false,
    reverseData: false,
    classNames: {
        chart: 'ct-chart-line',
        label: 'ct-label',
        labelGroup: 'ct-labels',
        series: 'ct-series',
        line: 'ct-line',
        point: 'ct-point',
        area: 'ct-area',
        grid: 'ct-grid',
        gridGroup: 'ct-grids',
        gridBackground: 'ct-grid-background',
        vertical: 'ct-vertical',
        horizontal: 'ct-horizontal',
        start: 'ct-start',
        end: 'ct-end'
    }
};

},
39:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.PRESET_STATE = void 0;
exports.group = group;
exports.gridLayer = gridLayer;
exports.labelLayer = labelLayer;
exports.seriesGroup = seriesGroup;
exports.presetConfig = presetConfig;
exports.createPreset = createPreset;
const chart_1 = __require(40);
const types_1 = __require(50);
const node_1 = __require(11);
const grid_1 = __require(51);
const label_1 = __require(52);
const svgLabels_1 = __require(53);
const responsive_1 = __require(54);
const extend_1 = __require(5);
const drawn = (axis) => ({
    ...axis,
    labelTransform: (0, label_1.labelTransformOf)(axis)
});
function frame(options, context, svgLabel) {
    return {
        svgLabel,
        area: context.area,
        padding: context.padding,
        axisX: drawn(options.axisX),
        axisY: drawn(options.axisY),
        classNames: options.classNames
    };
}
function group(className, children) {
    return (0, node_1.withFields)((0, node_1.node)('g', {}, className), { children });
}
function gridLayer(options, order = ['x', 'y']) {
    return {
        type: 'grid',
        coordinates: ['cartesian'],
        compose(context) {
            const lines = order.flatMap(dimension => {
                const axis = context.axes[dimension];
                return axis ? (0, grid_1.axisNodes)(axis, frame(options, context)).grids : [];
            });
            if (options.showGridBackground) {
                lines.unshift((0, grid_1.gridBackground)(context.area, options.classNames.gridBackground));
            }
            return [group(options.classNames.gridGroup, lines)];
        }
    };
}
function labelLayer(options, order = ['x', 'y']) {
    return {
        type: 'labels',
        coordinates: ['cartesian'],
        compose(context) {
            return [
                group(options.classNames.labelGroup, order.flatMap(dimension => {
                    const axis = context.axes[dimension];
                    if (!axis) {
                        return [];
                    }
                    const svgLabel = context.labels === 'svg'
                        ? (0, svgLabels_1.svgLabels)(context.measureText, options.labelKind ?? 'line', options[dimension === 'x' ? 'axisX' : 'axisY'].labelAlign)
                        : undefined;
                    return (0, grid_1.axisNodes)(axis, frame(options, context, svgLabel)).labels;
                }))
            ];
        }
    };
}
function seriesGroup(layer) {
    return {
        ...layer,
        compose: context => [group('', [...layer.compose(context)])]
    };
}
exports.PRESET_STATE = Symbol.for('chartist.presetState');
function rootStyle(getOptions, state) {
    return {
        name: 'preset-root-style',
        install(handle) {
            Object.defineProperty(handle, exports.PRESET_STATE, { value: state });
            handle.on('scene', ({ scene }) => {
                const { width = '100%', height = '100%' } = getOptions();
                return {
                    scene: scene.attr({ style: `width: ${width}; height: ${height};` })
                };
            });
        }
    };
}
function presetConfig(spec, data, options) {
    const resolved = (0, extend_1.extend)({}, spec.defaults, options);
    const { plugins, on, renderer } = (options ?? {});
    return {
        ...spec.config({ ...data, labels: data.labels || [], series: data.series || [] }, resolved),
        plugins,
        on,
        ...(renderer && { renderer })
    };
}
function createPreset(spec, target, initialData, options = {}, responsiveOptions, plugins = options
    .plugins) {
    let data = initialData;
    let base = (0, extend_1.extend)({}, spec.defaults, options);
    const watcher = (0, responsive_1.watchResponsive)(responsiveOptions ?? [], (typeof target === 'string' ? document.querySelector(target) : target) ??
        undefined, () => onResponsiveChange(), true);
    const withResponsive = (baseOptions) => (0, responsive_1.applyResponsive)((0, extend_1.extend)({}, baseOptions), responsiveOptions, watcher.matching, (result, overrides) => (0, extend_1.extend)({}, result, overrides));
    let current = withResponsive(base);
    const withState = (config) => ({
        ...config,
        preset: state
    });
    const controller = {
        get handle() {
            return handle;
        },
        setData(next) {
            next.labels = next.labels || [];
            next.series = next.series || [];
            data = next;
        },
        setOptions(next, override = false) {
            base = (0, extend_1.extend)({}, override ? base : spec.defaults, next);
            current = withResponsive(base);
        },
        render() {
            inner.update(withState(spec.config(data, current)));
        },
        options: () => current,
        data: () => data
    };
    const state = {
        kind: spec.kind,
        get options() {
            return current;
        },
        get data() {
            return data;
        },
        update(nextData, nextOptions, override) {
            if (nextData) {
                controller.setData(nextData);
            }
            if (nextOptions) {
                controller.setOptions(nextOptions, override);
            }
            controller.render();
        },
        detach: () => {
            if (ready) {
                handle.detach();
            }
            else {
                detachedEarly = true;
            }
        }
    };
    let ready = false;
    let detachedEarly = false;
    const inner = (0, chart_1.chart)(target, {
        ...withState(spec.config(data, current)),
        plugins: [rootStyle(() => current, state), ...(plugins ?? [])],
        on: options.on,
        renderer: options.renderer
    });
    function onResponsiveChange() {
        const previousOptions = current;
        current = withResponsive(base);
        inner.emit('responsive', { previousOptions, currentOptions: current });
        controller.render();
    }
    const handle = {
        container: inner.container,
        update(changes) {
            if (changes.data) {
                data = changes.data;
            }
            inner.update(changes);
            return handle;
        },
        setOptions(next, how) {
            controller.setOptions(next, !how?.replace);
            controller.render();
            return handle;
        },
        detach() {
            watcher.stop();
            inner.detach();
            return handle;
        },
        destroy() {
            handle.detach();
            inner.destroy();
        },
        emit: (name, payload) => (0, types_1.untyped)(inner).emit(name, payload),
        on: ((name, listener) => {
            inner.on(name, listener);
            return handle;
        }),
        off: ((name, listener) => {
            inner.off(name, listener);
            return handle;
        })
    };
    ready = true;
    if (detachedEarly) {
        handle.detach();
    }
    return controller;
}

},
40:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.chart = chart;
const emitter_1 = __require(41);
const phases_1 = __require(42);
const dom_1 = __require(44);
const measure_1 = __require(45);
const style_1 = __require(24);
const changes_1 = __require(46);
const className_1 = __require(47);
const hydration_1 = __require(48);
const plugins_1 = __require(49);
function fixedSize(value) {
    if (typeof value === 'number') {
        return value;
    }
    const match = value?.match(/^\s*(\d+(?:\.\d+)?)(?:px)?\s*$/);
    return match ? Number(match[1]) : undefined;
}
function resolveTarget(target) {
    const container = typeof target === 'string' ? document.querySelector(target) : target;
    if (!container) {
        throw new Error(`Target element ${typeof target === 'string' ? `"${target}"` : ''} is not found`);
    }
    return container;
}
function chart(target, config) {
    const container = resolveTarget(target);
    const emitter = (0, emitter_1.createPhaseEmitter)();
    const scope = (0, plugins_1.listenerScope)();
    const renderer = config.renderer ?? (0, dom_1.domRenderer)();
    const rendererMeasure = renderer.measureText;
    let measuredText = false;
    const measureText = (text, options) => {
        measuredText = true;
        return rendererMeasure
            ? rendererMeasure(text, { container, ...options })
            : (0, measure_1.estimateText)(text, options);
    };
    const rendererStyle = renderer.measureStyle;
    const measureStyle = rendererStyle &&
        ((property, options) => rendererStyle(property, { container, ...options }));
    let current = config;
    let effective = config;
    let watcher;
    let state;
    let output;
    let cleanups = [];
    let installed = { plugins: [], cleanups: [] };
    let layerOf;
    let observer;
    let destroyed = false;
    let attached = true;
    const provided = new Set();
    const view = container.ownerDocument.defaultView;
    const fonts = container.ownerDocument.fonts;
    const onFontsLoaded = () => {
        if (!destroyed && state && measuredText) {
            render('layout', 'fonts');
        }
    };
    let printed;
    let printing = false;
    function applyPrintViewBox() {
        printed?.removeAttribute('viewBox');
        printed = undefined;
        if (!printing || effective.viewBox || !state || !output?.elementOf) {
            return;
        }
        printed = output.elementOf(state.scene);
        printed?.setAttribute('viewBox', `0 0 ${state.layout.width} ${state.layout.height}`);
    }
    const onBeforePrint = () => {
        printing = true;
        applyPrintViewBox();
    };
    const onAfterPrint = () => {
        printing = false;
        applyPrintViewBox();
    };
    function measureSvg() {
        const width = String(effective.width ?? '100%');
        const height = String(effective.height ?? '100%');
        const probe = container.ownerDocument.createElementNS('http://www.w3.org/2000/svg', 'svg');
        probe.setAttribute('width', width);
        probe.setAttribute('height', height);
        const px = (value) => (typeof value === 'number' ? 'px' : '');
        (0, style_1.setStyle)(probe, `width: ${width}${px(effective.width)}; height: ${height}${px(effective.height)};`);
        container.appendChild(probe);
        const measured = { width: probe.clientWidth, height: probe.clientHeight };
        probe.remove();
        return measured;
    }
    function size() {
        const svg = measureSvg();
        return {
            width: effective.viewBox?.width ||
                svg.width ||
                (fixedSize(effective.width) ?? container.clientWidth),
            height: effective.viewBox?.height ||
                svg.height ||
                (fixedSize(effective.height) ?? container.clientHeight)
        };
    }
    function keyframes(previous, next, progress) {
        for (const plugin of installed.plugins) {
            const frames = plugin.keyframes?.(previous, next, progress);
            if (frames) {
                return frames;
            }
        }
        if (!state) {
            return undefined;
        }
        if (!layerOf) {
            const map = new WeakMap();
            const mark = (drawnNode, index) => {
                map.set(drawnNode, index);
                drawnNode.children.forEach(child => mark(child, index));
            };
            state.drawn.forEach(({ nodes }, index) => nodes.forEach(top => mark(top, index)));
            layerOf = map;
        }
        const index = layerOf.get(next);
        return index === undefined
            ? undefined
            : state.config.layers[index].keyframes?.(previous, next, state.drawn[index].context, progress);
    }
    function render(from, cause, correction = false) {
        measuredText = false;
        const previous = state;
        const previousOutput = output;
        const previousSvg = previous && previousOutput?.elementOf?.(previous.scene);
        if (previousSvg && !container.contains(previousSvg)) {
            console.warn("Chartist: other code removed the chart's svg, so it draws a new one. Render server markup into a container only once.");
        }
        const layOut = (layoutConfig, environment) => {
            state = (0, phases_1.runPipeline)(emitter, (0, className_1.withChartTypeClass)(layoutConfig), { ...environment, rootSize: (0, hydration_1.chartRootSize)(layoutConfig) }, previous, from);
            layerOf = undefined;
            return state.scene;
        };
        const pending = cleanups;
        let update;
        let rendered;
        if (cause === 'hydrate') {
            rendered = renderer.adopt?.(container, layout => layOut(current, { ...layout, measureText: measure_1.estimateText }));
            if (!rendered) {
                state = previous;
                return false;
            }
        }
        else {
            const scene = layOut(effective, {
                ...size(),
                measureText,
                measureStyle,
                labels: renderer.labels ?? 'html'
            });
            if (!correction) {
                cleanups = [];
                (0, plugins_1.runAll)(pending);
            }
            update =
                previous && previousOutput && !(0, changes_1.replacesOutput)(handle)
                    ? {
                        previous: previousOutput,
                        previousScene: previous.scene,
                        cause,
                        labels: state.data.labels,
                        previousLabels: previous.data.labels,
                        keyframes
                    }
                    : undefined;
            rendered = renderer.render(scene, container, update);
        }
        const { scene } = state;
        output = rendered;
        if (correction) {
            if (rendered.patched && !rendered.changes?.length) {
                return true;
            }
            cleanups = [];
            (0, plugins_1.runAll)(pending);
        }
        if (printing) {
            applyPrintViewBox();
        }
        const changes = update && rendered.patched && rendered.changes
            ? rendered.changes
            : (0, changes_1.replacementChanges)(previous?.scene, scene);
        const event = {
            scene,
            output: rendered,
            cause,
            changes,
            previous: previous?.scene,
            ...(cause === 'hydrate' && {
                hydration: { repaired: rendered.repaired }
            })
        };
        emitter.notify('render', event);
        const elementOf = (node) => rendered.elementOf?.(node) ?? previousOutput?.elementOf?.(node);
        cleanups = emitter
            .notify('mount', { ...event, elementOf, animation: rendered.animation })
            .filter((result) => typeof result === 'function');
        if (cause === 'hydrate' && !destroyed) {
            const svg = rendered.elementOf?.(scene);
            if (!scene.attrs.viewBox) {
                svg?.removeAttribute('viewBox');
            }
            svg?.removeAttribute(hydration_1.HYDRATION_ATTRIBUTE);
            render('resolve', 'resize', true);
        }
        return true;
    }
    function resolveResponsive() {
        const entries = current.responsive?.entries;
        effective = watcher
            ? watcher.matching.reduce((result, index) => ({ ...result, ...entries[index][1] }), current)
            : current;
    }
    function onResponsiveChange() {
        const previousConfig = effective;
        resolveResponsive();
        handle.emit('responsive', { previousConfig, currentConfig: effective });
        render('resolve', 'responsive');
    }
    function watch() {
        watcher?.stop();
        watcher = current.responsive?.watch(container, () => {
            if (!destroyed) {
                onResponsiveChange();
            }
        });
        resolveResponsive();
    }
    const handle = {
        container,
        update(changes) {
            current = { ...current, ...changes };
            if ('responsive' in changes) {
                watch();
            }
            else {
                resolveResponsive();
            }
            render('resolve', 'update');
            return handle;
        },
        detach() {
            attached = false;
            view?.removeEventListener('beforeprint', onBeforePrint);
            view?.removeEventListener('afterprint', onAfterPrint);
            onAfterPrint();
            observer?.disconnect();
            observer = undefined;
            fonts?.removeEventListener('loadingdone', onFontsLoaded);
            watcher?.stop();
            watcher = undefined;
            return handle;
        },
        destroy() {
            if (destroyed) {
                return;
            }
            destroyed = true;
            handle.detach();
            const pending = cleanups;
            cleanups = [];
            try {
                (0, plugins_1.runAll)(pending);
            }
            finally {
                output?.remove?.();
                emitter.clear();
                (0, plugins_1.runAll)([...installed.cleanups].reverse());
            }
        },
        ...(0, plugins_1.eventMethods)(emitter, () => handle, provided, scope)
    };
    fonts?.addEventListener('loadingdone', onFontsLoaded);
    view?.addEventListener('beforeprint', onBeforePrint);
    view?.addEventListener('afterprint', onAfterPrint);
    const Observer = view?.ResizeObserver ?? globalThis.ResizeObserver;
    if (typeof Observer !== 'undefined') {
        observer = new Observer(() => {
            if (destroyed || !state) {
                return;
            }
            if (watcher?.check()) {
                onResponsiveChange();
                return;
            }
            const { width, height } = size();
            if (width > 0 && height > 0 && (width !== state.layout.width || height !== state.layout.height)) {
                render('layout', 'resize');
            }
        });
        observer.observe(container);
    }
    installed = (0, plugins_1.installPlugins)(handle, config.plugins, provided, scope);
    (0, plugins_1.registerListeners)(handle, config.on);
    if (attached) {
        watch();
    }
    else {
        resolveResponsive();
    }
    if ((0, changes_1.replacesOutput)(handle) || !render('resolve', 'hydrate')) {
        render('resolve', 'create');
    }
    return handle;
}

},
41:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.createPhaseEmitter = createPhaseEmitter;
function without(entries, listener) {
    return entries.filter(entry => listener ? entry.listener !== listener : entry.owner !== 'user');
}
function createPhaseEmitter() {
    const listeners = new Map();
    let wildcards = [];
    function observe(name, value) {
        wildcards.forEach(({ listener }) => listener(name, value));
    }
    return {
        on(name, listener, owner = 'user') {
            if (name === '*') {
                wildcards = [
                    ...wildcards,
                    { listener: listener, owner }
                ];
            }
            else {
                listeners.set(name, [
                    ...(listeners.get(name) ?? []),
                    { listener: listener, owner }
                ]);
            }
        },
        off(name, listener) {
            if (name === '*') {
                wildcards = without(wildcards, listener);
            }
            else {
                listeners.set(name, without(listeners.get(name) ?? [], listener));
            }
        },
        transform(name, value) {
            let current = value;
            for (const { listener } of listeners.get(name) ?? []) {
                const result = listener(current);
                if (result === null) {
                    current = null;
                    break;
                }
                if (result !== undefined) {
                    current = result;
                }
            }
            observe(name, current);
            return current;
        },
        notify(name, value) {
            const results = (listeners.get(name) ?? []).map(({ listener }) => listener(value));
            observe(name, value);
            return results;
        },
        clear() {
            listeners.clear();
            wildcards = [];
        }
    };
}

},
42:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.DEFAULT_PADDING = void 0;
exports.resolve = resolve;
exports.prepare = prepare;
exports.layout = layout;
exports.compose = compose;
exports.scene = scene;
exports.runPipeline = runPipeline;
const node_1 = __require(11);
const tree_1 = __require(43);
exports.DEFAULT_PADDING = {
    top: 15,
    right: 15,
    bottom: 5,
    left: 10
};
function normalizePadding(padding) {
    if (typeof padding === 'number') {
        return { top: padding, right: padding, bottom: padding, left: padding };
    }
    return { ...exports.DEFAULT_PADDING, ...padding };
}
function check(value, phase) {
    if (value === null || value === undefined) {
        throw new Error(`Chartist: a "${phase}" listener returned null`);
    }
    return value;
}
function resolve(emitter, options) {
    const config = {
        data: options.data,
        layers: options.layers,
        coordinates: options.coordinates ?? 'cartesian',
        padding: normalizePadding(options.padding),
        axes: options.axes,
        width: options.width,
        height: options.height,
        viewBox: options.viewBox,
        className: options.className,
        labels: options.labels,
        preset: options.preset
    };
    const resolved = check(emitter.transform('resolve', { config }), 'resolve').config;
    for (const layer of resolved.layers) {
        if (!layer.coordinates.includes(resolved.coordinates)) {
            throw new Error(`Layer "${layer.type}" does not support ${resolved.coordinates} coordinates`);
        }
    }
    return resolved;
}
function prepareSeries(series) {
    if (Array.isArray(series)) {
        return { values: series };
    }
    if (series && typeof series === 'object' && 'data' in series) {
        const { data, name, className, meta } = series;
        return { name, className, meta, values: data };
    }
    return { values: [series] };
}
function prepare(emitter, config) {
    const { labels = [], series } = config.data;
    const flat = series.every(entry => !Array.isArray(entry) &&
        !(entry && typeof entry === 'object' && 'data' in entry));
    const data = flat && series.length
        ? { labels, series: [{ values: series }], flat: true }
        : { labels, series: series.map(prepareSeries) };
    return check(emitter.transform('prepare', { data }), 'prepare').data;
}
function validate(result) {
    const { area } = result;
    const values = [
        result.width,
        result.height,
        area.x1,
        area.x2,
        area.y1,
        area.y2,
        area.width,
        area.height
    ];
    if (!values.every(Number.isFinite) || area.width < 0 || area.height < 0) {
        throw new Error(`Chartist: invalid layout after the "layout" phase (area ${JSON.stringify(area)})`);
    }
}
const SIDES = ['top', 'right', 'bottom', 'left'];
const bySide = (value) => Object.fromEntries(SIDES.map(side => [side, value(side)]));
function layerDataOf(data, binding) {
    const selection = data.flat ? undefined : binding?.series;
    return {
        selection,
        data: selection
            ? { ...data, series: selection.map(i => data.series[i]) }
            : data
    };
}
function reserveRoom(config, data, bindings, context) {
    return config.layers.map((layer, layerIndex) => {
        const room = layer.inset?.({
            ...context,
            data: layerDataOf(data, bindings[layerIndex]).data,
            layerIndex,
            axes: config.axes?.definitions ?? [],
            padding: config.padding
        }) ?? {};
        let reserved = 0;
        const sides = bySide(side => {
            const value = room[side] ?? 0;
            if (!(value >= 0 && value < Infinity)) {
                throw new Error(`Chartist: layer "${layer.type}" reserved invalid room`);
            }
            reserved += value;
            return value;
        });
        return reserved ? sides : undefined;
    });
}
function insetAreasOf(insets, area, config) {
    const used = bySide(() => 0);
    for (const definition of config.axes?.definitions ?? []) {
        used[definition.side] += definition.offset || 0;
    }
    return insets.map(room => room &&
        Object.fromEntries(SIDES.filter(side => room[side]).map(side => {
            const size = room[side];
            const start = side === 'top'
                ? area.y2 - used[side] - size
                : side === 'bottom'
                    ? area.y1 + used[side]
                    : side === 'left'
                        ? area.x1 - used[side] - size
                        : area.x2 + used[side];
            used[side] += size;
            return [
                side,
                side === 'top' || side === 'bottom'
                    ? { ...area, y2: start, y1: start + size, height: size }
                    : { ...area, x1: start, x2: start + size, width: size }
            ];
        })));
}
function layout(emitter, config, width, height, insets = []) {
    const inset = insets.some(Boolean)
        ? bySide(side => insets.reduce((sum, room) => sum + (room?.[side] ?? 0), 0))
        : undefined;
    const padding = inset
        ? bySide(side => config.padding[side] + inset[side])
        : config.padding;
    let initial;
    if (config.axes) {
        initial = { ...config.axes.area(width, height, padding), padding };
    }
    else {
        const w = Math.max(width, padding.left + padding.right);
        const h = Math.max(height, padding.top + padding.bottom);
        const x1 = padding.left;
        const y2 = padding.top;
        const x2 = Math.max(w - padding.right, x1 + 1);
        const y1 = Math.max(h - padding.bottom, y2 + 1);
        const area = { x1, y1, x2, y2, width: x2 - x1, height: y1 - y2 };
        initial = { width: w, height: h, padding, area };
    }
    if (inset) {
        initial = { ...initial, inset };
    }
    const insetAreas = inset ? insetAreasOf(insets, initial.area, config) : [];
    const result = check(emitter.transform('layout', initial), 'layout');
    validate(result);
    return { layout: result, insetAreas };
}
function compose(emitter, config, data, area, measureText, axes = {}, normalized, padding = config.padding, bindings = [], labels = 'html', measureStyle, drawn = [], insetAreas = []) {
    const byId = new Map((axes.all ?? []).map(axis => [axis.id, axis]));
    const layers = config.layers.map((layer, layerIndex) => {
        const binding = bindings[layerIndex] ?? {};
        const { selection, data: layerData } = layerDataOf(data, binding);
        const layerNormalized = selection && normalized
            ? {
                ...normalized,
                series: selection.map(i => normalized.series[i])
            }
            : normalized;
        const context = {
            data: layerData,
            area,
            padding,
            layerIndex,
            coordinates: config.coordinates,
            measureText,
            axes: {
                x: (binding.x && byId.get(binding.x)) || axes.x,
                y: (binding.y && byId.get(binding.y)) || axes.y,
                all: axes.all
            },
            normalized: layerNormalized,
            seriesIndexes: selection,
            labels,
            measureStyle,
            ...(insetAreas[layerIndex] ? { insetArea: insetAreas[layerIndex] } : {})
        };
        const nodes = layer
            .compose(context)
            .map(top => (0, tree_1.assignKeys)(top, layerIndex));
        drawn.push({ nodes: [], context });
        return { layer, context, nodes, layerIndex };
    });
    const refiners = layers.flatMap(({ layer, context }) => layer.refine ? [{ refine: layer.refine.bind(layer), context }] : []);
    const refine = (current) => refiners.reduce((refined, { refine: refineNode, context }) => {
        const result = refineNode(refined, context);
        return result
            ? (0, node_1.withFields)(result, {
                key: refined.key,
                children: refined.children
            })
            : refined;
    }, current);
    const emit = (nodes, layerIndex) => {
        for (const top of nodes) {
            const result = (0, tree_1.mapNodes)(top, current => current.role === undefined
                ? undefined
                : emitter.transform('compose', refiners.length > 0 ? refine(current) : current));
            if (result) {
                drawn[layerIndex].nodes.push(result);
            }
        }
    };
    for (const { nodes, layerIndex } of layers) {
        emit(nodes, layerIndex);
    }
    const finished = layers.flatMap(({ layer, layerIndex }) => layer.annotate ? [] : drawn[layerIndex].nodes);
    for (const { layer, context, layerIndex } of layers) {
        if (layer.annotate) {
            emit(layer
                .annotate(finished, context)
                .map(top => (0, tree_1.assignKeys)(top, layerIndex)), layerIndex);
        }
    }
    return drawn.flatMap(entry => entry.nodes);
}
function scene(emitter, config, children, size) {
    const root = (0, node_1.node)('svg', {
        width: size.width,
        height: size.height,
        viewBox: config.viewBox
            ? `0 0 ${config.viewBox.width} ${config.viewBox.height}`
            : undefined
    }, config.className);
    const built = children.length ? (0, node_1.withFields)(root, { children }) : root;
    return check(emitter.transform('scene', { scene: built }), 'scene').scene;
}
function runPipeline(emitter, options, environment, previous, from = 'resolve') {
    const reuse = from === 'layout' && previous;
    const config = reuse ? previous.config : resolve(emitter, options);
    const data = reuse ? previous.data : prepare(emitter, config);
    const bindings = config.axes?.bind?.(config.layers, data) ?? [];
    const { className } = config;
    const withRootClass = (measure) => (className && measure
        ? (value, measureOptions) => measure(value, { rootClass: className, ...measureOptions })
        : measure);
    const measureText = withRootClass(environment.measureText);
    const measureStyle = withRootClass(environment.measureStyle);
    const labels = config.labels ?? environment.labels ?? 'html';
    const insets = config.layers.some(layer => layer.inset)
        ? reserveRoom(config, data, bindings, {
            width: environment.width,
            height: environment.height,
            coordinates: config.coordinates,
            labels,
            measureText,
            measureStyle
        })
        : [];
    const { layout: laidOut, insetAreas } = layout(emitter, config, environment.width, environment.height, insets);
    const { axes = {}, normalized = undefined } = config.axes?.create(data, laidOut.area, bindings, config.layers) ?? {};
    const drawn = [];
    const children = compose(emitter, config, data, laidOut.area, measureText, axes, normalized, laidOut.padding, bindings, labels, measureStyle, drawn, insetAreas);
    const built = scene(emitter, config, children, environment.rootSize ?? {
        width: config.width ?? laidOut.width,
        height: config.height ?? laidOut.height
    });
    return {
        config,
        data,
        layout: laidOut,
        axes,
        normalized,
        scene: built,
        drawn
    };
}

},
43:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.findAll = findAll;
exports.mapNodes = mapNodes;
exports.assignKeys = assignKeys;
const node_1 = __require(11);
function matches(candidate, query) {
    return ((query.role === undefined || candidate.role === query.role) &&
        (query.key === undefined || candidate.key === query.key) &&
        (query.seriesIndex === undefined ||
            candidate.ctx?.seriesIndex === query.seriesIndex) &&
        (query.valueIndex === undefined ||
            candidate.ctx?.valueIndex === query.valueIndex));
}
function findAll(scene, query = {}) {
    const found = [];
    const visit = (current) => {
        if (matches(current, query)) {
            found.push(current);
        }
        current.children.forEach(visit);
    };
    visit(scene);
    return found;
}
function mapNodes(scene, mapper) {
    let children = scene.children;
    let changed = false;
    const mapped = [];
    for (const child of children) {
        const result = mapNodes(child, mapper);
        if (result !== child) {
            changed = true;
        }
        if (result) {
            mapped.push(result);
        }
    }
    if (changed) {
        children = mapped;
    }
    const current = changed ? (0, node_1.withFields)(scene, { children }) : scene;
    const result = mapper(current);
    return result === undefined ? current : result;
}
function assignKeys(scene, layerIndex) {
    return mapNodes(scene, current => {
        const seriesIndex = current.ctx?.seriesIndex;
        if (current.key !== undefined || seriesIndex === undefined) {
            return undefined;
        }
        const valueIndex = current.ctx?.valueIndex;
        return (0, node_1.withFields)(current, {
            key: valueIndex === undefined
                ? `${layerIndex}/${seriesIndex}`
                : `${layerIndex}/${seriesIndex}/${valueIndex}`
        });
    });
}

},
44:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.applyAttribute = applyAttribute;
exports.renderElement = renderElement;
exports.domRenderer = domRenderer;
const constants_1 = __require(10);
const measure_1 = __require(45);
const style_1 = __require(24);
function applyAttribute(element, name, value) {
    const separator = name.indexOf(':');
    const prefix = separator > 0 ? name.slice(0, separator) : '';
    if (name === 'style') {
        (0, style_1.setStyle)(element, String(value));
    }
    else if (prefix && prefix !== 'xmlns' && constants_1.namespaces[prefix]) {
        element.setAttributeNS(constants_1.namespaces[prefix], name, String(value));
    }
    else {
        element.setAttribute(name, String(value));
    }
}
function renderElement(current, document, options = {}) {
    const { html = false, created } = options;
    const element = document.createElementNS(html ? constants_1.namespaces.xhtml : constants_1.namespaces.svg, current.name);
    if (current.classes.length) {
        element.setAttribute('class', current.classes.join(' '));
    }
    for (const [name, value] of Object.entries(current.attrs)) {
        applyAttribute(element, name, value);
    }
    if (current.content) {
        element.appendChild(document.createTextNode(current.content));
    }
    const childOptions = html || current.name !== 'foreignObject'
        ? options
        : { ...options, html: true };
    for (const child of current.children) {
        element.appendChild(renderElement(child, document, childOptions));
    }
    created?.(current, element);
    return element;
}
function removePrevious(container) {
    Array.from(container.querySelectorAll('svg'))
        .filter(svg => svg.getAttributeNS(constants_1.namespaces.xmlns, 'ct') ||
        svg.getAttribute('xmlns:ct') === constants_1.namespaces.ct)
        .forEach(svg => svg.remove());
}
function probe(document, name, options, read) {
    const svg = document.createElementNS(constants_1.namespaces.svg, 'svg');
    (0, style_1.setStyle)(svg, 'position: absolute; visibility: hidden; width: 0; height: 0;');
    if (options.rootClass) {
        svg.setAttribute('class', options.rootClass);
    }
    const node = document.createElementNS(constants_1.namespaces.svg, name);
    if (options.classes?.length) {
        node.setAttribute('class', options.classes.join(' '));
    }
    svg.appendChild(node);
    (options.container ?? document.body).appendChild(svg);
    try {
        return read(node);
    }
    finally {
        svg.remove();
    }
}
function measureInDocument(document) {
    return (text, options = {}) => probe(document, 'text', options, node => {
        if (options.fontSize) {
            node.setAttribute('font-size', String(options.fontSize));
        }
        node.textContent = text;
        if (typeof node.getBBox !== 'function') {
            return (0, measure_1.estimateText)(text, options);
        }
        const box = node.getBBox();
        const fontSize = parseFloat(document.defaultView?.getComputedStyle(node).fontSize ?? '');
        return box.width || box.height
            ? {
                width: box.width,
                height: box.height,
                ...(fontSize > 0 && { fontSize })
            }
            : (0, measure_1.estimateText)(text, options);
    });
}
// Devicecode local adaptation: retain Chartist's SVG and matching descendants
// across live frames. Chartist still generates the entire scene; this only
// reconciles its DOM output, including the scene-to-element mapping.
function reconcileOutput(previous, next, retained) {
    if (previous.nodeType !== next.nodeType || previous.nodeName !== next.nodeName ||
        previous.namespaceURI !== next.namespaceURI) {
        previous.replaceWith(next);
        return next;
    }
    if (next.nodeType !== 1) {
        if (previous.nodeValue !== next.nodeValue) previous.nodeValue = next.nodeValue;
        return previous;
    }
    retained.set(next, previous);
    for (const attr of Array.from(previous.attributes)) {
        if (!next.hasAttributeNS(attr.namespaceURI, attr.localName))
            previous.removeAttributeNS(attr.namespaceURI, attr.localName);
    }
    for (const attr of Array.from(next.attributes)) {
        if (previous.getAttributeNS(attr.namespaceURI, attr.localName) !== attr.value)
            previous.setAttributeNS(attr.namespaceURI, attr.name, attr.value);
    }
    const incoming = Array.from(next.childNodes);
    for (let i = 0; i < incoming.length; i++) {
        const old = previous.childNodes[i];
        if (old) reconcileOutput(old, incoming[i], retained);
        else previous.appendChild(incoming[i]);
    }
    while (previous.childNodes.length > incoming.length) previous.lastChild.remove();
    return previous;
}
function domRenderer() {
    return {
        labels: 'html',
        render(scene, container, update) {
            const document = container.ownerDocument;
            const elements = new WeakMap();
            const retained = new WeakMap();
            const next = renderElement(scene, document, {
                created: (node, element) => elements.set(node, element)
            });
            next.setAttributeNS(constants_1.namespaces.xmlns, 'xmlns:ct', constants_1.namespaces.ct);
            const previous = update?.previous?.svg;
            let svg;
            if (previous && previous.parentNode === container) {
                svg = reconcileOutput(previous, next, retained);
            } else {
                removePrevious(container);
                container.appendChild(next);
                svg = next;
            }
            return {
                svg,
                elementOf: (node) => { const element = elements.get(node); return retained.get(element) ?? element; },
                remove: () => svg.remove()
            };
        },
        measureText(text, options) {
            const document = options?.container?.ownerDocument ?? globalThis.document;
            return document
                ? measureInDocument(document)(text, options)
                : (0, measure_1.estimateText)(text, options);
        },
        measureStyle(property, options = {}) {
            const document = options.container?.ownerDocument ?? globalThis.document;
            const view = document?.defaultView;
            return view
                ? probe(document, 'path', options, node => view.getComputedStyle(node).getPropertyValue(property)) || undefined
                : undefined;
        }
    };
}

},
45:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.estimateText = exports.textAscent = exports.DEFAULT_FONT_SIZE = void 0;
exports.DEFAULT_FONT_SIZE = 12;
exports.textAscent = 0.85;
const estimateText = (text, options = {}) => {
    const fontSize = options.fontSize ?? exports.DEFAULT_FONT_SIZE;
    return {
        width: text.length * fontSize * 0.6,
        height: fontSize * 1.2,
        fontSize
    };
};
exports.estimateText = estimateText;

},
46:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.replacesOutput = exports.REPLACES_OUTPUT = void 0;
exports.replacementChanges = replacementChanges;
function each(current, op, into) {
    into.push({ op, node: current });
    current.children.forEach(child => each(child, op, into));
}
function replacementChanges(previous, next) {
    const changes = [];
    if (previous) {
        each(previous, 'remove', changes);
    }
    each(next, 'add', changes);
    return changes;
}
exports.REPLACES_OUTPUT = Symbol.for('chartist.replacesOutput');
const replacesOutput = (handle) => handle[exports.REPLACES_OUTPUT] === true;
exports.replacesOutput = replacesOutput;

},
47:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.chartTypeClass = chartTypeClass;
exports.withChartTypeClass = withChartTypeClass;
function chartTypeClass(layers) {
    const types = layers.map(layer => layer.chartType ?? layer.type);
    if (types.includes('bar')) {
        return 'ct-chart-bar';
    }
    if (types.includes('donut')) {
        return 'ct-chart-donut';
    }
    return types.includes('pie') ? 'ct-chart-pie' : 'ct-chart-line';
}
function withChartTypeClass(config) {
    return config.className === undefined
        ? { ...config, className: chartTypeClass(config.layers) }
        : config;
}

},
48:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.chartRootSize = exports.HYDRATION_ATTRIBUTE = void 0;
exports.HYDRATION_ATTRIBUTE = 'data-ct-hydrate';
const chartRootSize = (config) => ({
    width: config.width ?? '100%',
    height: config.height ?? '100%'
});
exports.chartRootSize = chartRootSize;

},
49:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.listenerScope = void 0;
exports.asUserListeners = asUserListeners;
exports.installPlugins = installPlugins;
exports.runAll = runAll;
exports.registerListeners = registerListeners;
exports.eventMethods = eventMethods;
const types_1 = __require(50);
const PHASES = new Set([
    'resolve',
    'prepare',
    'layout',
    'compose',
    'scene',
    'render',
    'mount'
]);
const LEGACY_EVENTS = new Set([
    'data',
    'optionsChanged',
    'draw',
    'created',
    'animationBegin',
    'animationEnd'
]);
const warnedEvents = new Set();
function warn(message) {
    console.warn(message);
}
function normalize(plugins) {
    return plugins.map(entry => {
        const [plugin, options] = Array.isArray(entry) ? entry : [entry];
        if (typeof plugin === 'function') {
            throw new Error(`Chartist: the plugin "${plugin.name || 'anonymous'}" is a 1.x plugin (a plain function). ` +
                'chart() and the preset functions accept only v2 plugins; convert it with fromLegacyPlugin() from chartist/compat.');
        }
        return [plugin, options];
    });
}
const scopes = new WeakMap();
const listenerScope = () => ({ owner: 'user' });
exports.listenerScope = listenerScope;
function addingAs(scope, owner, add) {
    const previous = scope.owner;
    scope.owner = owner;
    try {
        add();
    }
    finally {
        scope.owner = previous;
    }
}
function asUserListeners(chart, add) {
    const scope = scopes.get(chart);
    if (scope) {
        addingAs(scope, 'user', add);
    }
    else {
        add();
    }
}
function installPlugins(chart, plugins = [], provided, scope) {
    scopes.set(chart, scope);
    const entries = normalize(plugins);
    for (const [plugin] of entries) {
        plugin.provides?.forEach(name => provided.add(name));
    }
    const cleanups = [];
    for (const [plugin, options] of entries) {
        addingAs(scope, 'plugin', () => {
            const cleanup = plugin.install(chart, options);
            if (typeof cleanup === 'function') {
                cleanups.push(cleanup);
            }
        });
    }
    return { plugins: entries.map(([plugin]) => plugin), cleanups };
}
function runAll(functions) {
    const errors = [];
    for (const run of functions) {
        try {
            run();
        }
        catch (error) {
            errors.push(error);
        }
    }
    if (errors.length) {
        throw errors[0];
    }
}
function registerListeners(chart, listeners = {}) {
    for (const [name, listener] of Object.entries(listeners)) {
        if (listener) {
            (0, types_1.untyped)(chart).on(name, listener);
        }
    }
}
function eventMethods(emitter, handle, provided, scope) {
    return {
        on: ((name, listener) => {
            if (LEGACY_EVENTS.has(name) &&
                !provided.has(name) &&
                !warnedEvents.has(name)) {
                warnedEvents.add(name);
                warn(`Chartist: "${name}" is a 1.x event. v2 charts emit it only with the compat plugin: add compat from chartist/compat to plugins (see the migration guide).`);
            }
            emitter.on(name, listener, scope.owner);
            return handle();
        }),
        off: ((name, listener) => {
            emitter.off(name, listener);
            return handle();
        }),
        emit(name, payload) {
            if (PHASES.has(name)) {
                throw new Error(`Chartist: "${name}" is a phase event; plugins can't emit phase events`);
            }
            emitter.notify(name, payload);
        }
    };
}

},
50:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.untyped = void 0;
exports.withOptions = withOptions;
function withOptions(plugin, options) {
    return [plugin, options];
}
const untyped = (handle) => handle;
exports.untyped = untyped;

},
51:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.axisNodes = axisNodes;
exports.gridBackground = gridBackground;
const node_1 = __require(11);
const utils_1 = __require(7);
const UNITS = {
    x: {
        pos: 'x',
        len: 'width',
        counterPos: 'y',
        counterLen: 'height',
        dir: 'horizontal'
    },
    y: {
        pos: 'y',
        len: 'height',
        counterPos: 'x',
        counterLen: 'width',
        dir: 'vertical'
    }
};
function axisNodes(axis, frame) {
    const { area, padding, classNames } = frame;
    const units = UNITS[axis.dimension];
    const options = (frame.options ??
        (axis.dimension === 'x' ? frame.axisX : frame.axisY));
    const place = frame.place;
    const projected = axis.ticks.map((tick, i) => axis.project(tick, i));
    const labelValues = axis.ticks.map(options.labelTransform);
    const gridOffset = axis.dimension === 'x' ? area.y2 : area.x1;
    const gridLength = axis.dimension === 'x' ? area.height : area.width;
    const grids = [];
    const labels = [];
    const gridLine = (position, ctx, extra = '') => {
        const attrs = {
            [`${units.pos}1`]: position,
            [`${units.pos}2`]: position,
            [`${units.counterPos}1`]: gridOffset,
            [`${units.counterPos}2`]: gridOffset + gridLength
        };
        grids.push((0, node_1.node)('line', attrs, `${classNames.grid} ${classNames[units.dir]}${extra}`, { role: 'grid', ctx: { axis, ...ctx, ...attrs } }));
    };
    if (options.showGrid) {
        axis.minorTicks?.forEach((tick, index) => {
            const relative = axis.project(tick);
            if (relative >= 0 && relative <= axis.length) {
                gridLine(axis.dimension === 'x' ? area.x1 + relative : area.y1 - relative, { index, minor: true }, ` ${classNames.gridMinor ?? 'ct-grid-minor'}`);
            }
        });
    }
    projected.forEach((relative, index) => {
        const labelValue = labelValues[index];
        const labelLength = index + 1 < projected.length
            ? projected[index + 1] - relative
            : Math.max(axis.length - relative, axis.length / axis.ticks.length);
        if (labelValue !== '' && (0, utils_1.isFalseyButZero)(labelValue)) {
            return;
        }
        let position;
        let labelOffset = { x: 0, y: 0 };
        if (place) {
            ({ position, labelOffset } = place(axis, relative, labelLength, options, area));
        }
        else if (axis.dimension === 'x') {
            const axisX = frame.axisX;
            position = area.x1 + relative;
            labelOffset.x = axisX.labelOffset.x;
            labelOffset.y =
                axisX.position === 'start'
                    ? padding.top + axisX.labelOffset.y + 5
                    : area.y1 + axisX.labelOffset.y + 5;
        }
        else {
            const axisY = frame.axisY;
            position = area.y1 - relative;
            labelOffset.y = axisY.labelOffset.y - labelLength;
            labelOffset.x =
                axisY.position === 'start'
                    ? padding.left + axisY.labelOffset.x
                    : area.x2 + axisY.labelOffset.x + 10;
        }
        if (options.showGrid) {
            gridLine(position, { index });
        }
        if (options.showLabel) {
            const attrs = {
                [units.pos]: position + labelOffset[units.pos],
                [units.counterPos]: labelOffset[units.counterPos],
                [units.len]: labelLength,
                [units.counterLen]: Math.max(0, options.offset - 10)
            };
            const atStart = frame.atStart ?? options.position === 'start';
            const classes = [
                classNames.label,
                classNames[units.dir],
                atStart ? classNames.start : classNames.end
            ].join(' ');
            const ctx = {
                kind: 'axis',
                axis,
                index,
                text: labelValue,
                ...attrs
            };
            if (frame.svgLabel) {
                const label = frame.svgLabel(String(labelValue), attrs, classes, axis.dimension, atStart);
                if (label) {
                    labels.push((0, node_1.withFields)(label, { role: 'label', ctx }));
                }
                return;
            }
            const style = `${units.len}: ${Math.round(attrs[units.len])}px; ` +
                `${units.counterLen}: ${Math.round(attrs[units.counterLen])}px;`;
            const span = (0, node_1.node)('span', { style }, classes).text(String(labelValue));
            labels.push((0, node_1.node)('foreignObject', { style: 'overflow: visible;', ...attrs }, '', {
                role: 'label',
                ctx
            }).append(span));
        }
    });
    return { grids, labels };
}
function gridBackground(area, className) {
    return (0, node_1.node)('rect', { x: area.x1, y: area.y2, width: area.width, height: area.height }, className, { role: 'gridBackground' });
}

},
52:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.labelTransformOf = labelTransformOf;
function labelTransformOf(options) {
    return (options.labelTransform ??
        options.labelInterpolationFnc ??
        (value => value));
}

},
53:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.labelAlign = labelAlign;
exports.wrapText = wrapText;
exports.svgLabels = svgLabels;
const measure_1 = __require(45);
const node_1 = __require(11);
function labelAlign(kind, dimension, atStart) {
    const vertical = atStart ? 'bottom' : 'top';
    if (dimension === 'x') {
        return {
            vertical,
            horizontal: kind === 'bar' ? 'middle' : 'start'
        };
    }
    return {
        vertical: kind === 'horizontalBar' ? 'middle' : 'bottom',
        horizontal: atStart ? 'end' : 'start'
    };
}
function wrapText(text, width, widthOf) {
    const lines = [];
    let line = '';
    for (const word of text.split(/\s+/).filter(Boolean)) {
        const candidate = line ? `${line} ${word}` : word;
        if (line && widthOf(candidate) > width) {
            lines.push(line);
            line = word;
        }
        else {
            line = candidate;
        }
    }
    if (line) {
        lines.push(line);
    }
    return lines;
}
function svgLabels(measureText, kind, override = {}) {
    return (text, box, classes, dimension, atStart) => {
        const classList = classes.split(' ');
        const measure = (value) => measureText(value, { classes: classList });
        const lines = wrapText(text, Math.round(box.width), line => measure(line).width);
        if (!lines.length) {
            return undefined;
        }
        const metrics = measure(lines[0]);
        const fontSize = metrics.fontSize ?? metrics.height / 1.2;
        const align = { ...labelAlign(kind, dimension, atStart), ...override };
        const blockHeight = lines.length * fontSize;
        const top = align.vertical === 'top'
            ? box.y
            : align.vertical === 'middle'
                ? box.y + (box.height - blockHeight) / 2
                : box.y + box.height - blockHeight;
        const x = align.horizontal === 'start'
            ? box.x
            : align.horizontal === 'middle'
                ? box.x + box.width / 2
                : box.x + box.width;
        const round = (value) => Math.round(value * 100) / 100;
        return (0, node_1.withFields)((0, node_1.node)('text', {
            x: round(x),
            y: round(top + measure_1.textAscent * fontSize),
            'text-anchor': align.horizontal
        }, classes), {
            children: lines.map((line, index) => (0, node_1.node)('tspan', {
                x: round(x),
                y: round(top + (index + measure_1.textAscent) * fontSize)
            }).text(line))
        });
    };
}

},
54:function(module,exports){
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.container = container;
exports.isContainerCondition = isContainerCondition;
exports.resetResponsiveWarning = resetResponsiveWarning;
exports.watchResponsive = watchResponsive;
exports.responsive = responsive;
exports.applyResponsive = applyResponsive;
function container(query) {
    return Object.freeze({ type: 'container', query });
}
function isContainerCondition(condition) {
    return (typeof condition === 'object' &&
        condition !== null &&
        condition.type === 'container');
}
let warned = false;
function warnMissingApi() {
    if (!warned) {
        warned = true;
        console.warn('Chartist: container() needs Element.matchContainer(); ' +
            'load the match-container polyfill. Container entries are ignored.');
    }
}
function resetResponsiveWarning() {
    warned = false;
}
const sameIndexes = (a, b) => a.length === b.length && a.every((value, i) => value === b[i]);
function watchResponsive(entries, host, onChange, observeResize = false) {
    const view = host?.ownerDocument.defaultView ??
        (typeof window !== 'undefined' ? window : undefined);
    let probe;
    const lists = entries.map(([condition]) => {
        if (!isContainerCondition(condition)) {
            return view?.matchMedia?.(condition);
        }
        if (!host) {
            return undefined;
        }
        const element = host.ownerDocument.createElement('span');
        const match = element
            .matchContainer;
        if (typeof match !== 'function') {
            warnMissingApi();
            return undefined;
        }
        if (!probe) {
            probe = host.appendChild(element);
            probe.className = 'ct-probe';
            probe.setAttribute('aria-hidden', 'true');
            probe.style.cssText =
                'position:absolute;width:0;height:0;overflow:hidden';
        }
        try {
            return probe.matchContainer(condition.query);
        }
        catch (error) {
            probe.remove();
            throw new Error(`Chartist: invalid container condition "${condition.query}": ${error.message}`);
        }
    });
    const read = () => lists.flatMap((list, index) => (list?.matches ? [index] : []));
    const watcher = {
        matching: read(),
        check() {
            const next = read();
            if (sameIndexes(next, watcher.matching)) {
                return false;
            }
            watcher.matching = next;
            return true;
        },
        stop() {
            lists.forEach(list => list?.removeEventListener?.('change', onEvent));
            observer?.disconnect();
            probe?.remove();
        }
    };
    function onEvent() {
        if (watcher.check()) {
            onChange();
        }
    }
    lists.forEach(list => list?.addEventListener?.('change', onEvent));
    const Observer = view?.ResizeObserver ?? globalThis.ResizeObserver;
    const observer = observeResize && probe && typeof Observer !== 'undefined'
        ? new Observer(onEvent)
        : undefined;
    if (observer && host) {
        observer.observe(host);
    }
    return watcher;
}
function responsive(entries) {
    return {
        entries,
        watch: (host, onChange) => watchResponsive(entries, host, onChange)
    };
}
function applyResponsive(base, entries, matching, merge) {
    return matching.reduce((result, index) => merge(result, entries[index][1]), base);
}

},
};
const __cache=Object.create(null);
function __require(id){
 if(__cache[id])return __cache[id].exports;
 const module={exports:{}};__cache[id]=module;__modules[id](module,module.exports);return module.exports;
}
const __chartist=__require(0);
export const lineChart=__chartist.lineChart;
export const lineChartConfig=__chartist.lineChartConfig;

// Additional Chartist v2 exports used for LOCF time-series rendering.
export const SvgPath=__require(30).SvgPath;
export const fixedScaleAxis=__require(37).fixedScaleAxis;
