import fs from 'node:fs';
import path from 'node:path';

const identifier = /^[A-Za-z_]\w*$/;
const objectType = /^Ax(Class|Table|Form|Edt|Enum|Query|View|Map|Report|DataEntityView|Menu|MenuItem\w+|Security\w+)$/i;
const target = /\[\s*ExtensionOf\s*\(\s*(table|form|class)Str\s*\(\s*([A-Za-z_]\w*)\s*\)\s*\)\s*\]/i;

function classDeclaration(file) {
    const xml = fs.readFileSync(file, 'utf8');
    const declaration = /<(?:\w+:)?Declaration\b[^>]*>([\s\S]*?)<\/(?:\w+:)?Declaration\s*>/i.exec(xml)?.[1] ?? '';
    return declaration.replace(/\/\*[\s\S]*?\*\/|\/\/[^\r\n]*/g, '');
}

// Count each distinct name once, even when a table, form and menu item share it.
export function inferNaming(modelDir, uncertain = {}) {
    const root = path.parse(path.resolve(modelDir)).root;
    let dir = root;
    for (const part of path.relative(root, modelDir).split(path.sep)) {
        dir = path.join(dir, part);
        if (!fs.lstatSync(dir, { throwIfNoEntry: false })?.isDirectory()) return {};
    }
    const samples = { prefix: new Map(), element: new Map(), table: new Map(), form: new Map(), class: new Map() };
    for (const dir of fs.readdirSync(modelDir, { withFileTypes: true })) {
        if (!dir.isDirectory()) continue; // excludes junctions and symlinks
        const extension = /^Ax\w+Extension$/i.test(dir.name);
        if (!extension && !objectType.test(dir.name)) continue;
        const folder = path.join(modelDir, dir.name);
        for (const file of fs.readdirSync(folder, { withFileTypes: true })) {
            if (!file.isFile() || !/\.xml$/i.test(file.name)) continue;
            const name = file.name.slice(0, -4);
            if (extension) {
                const parts = name.split('.');
                if (parts.length === 2 && parts.every((part) => identifier.test(part))) samples.element.set(name, '{0}.' + parts[1]);
                continue;
            }
            if (!identifier.test(name) || /(?:Staging|FormAdaptor)$/i.test(name)) continue;
            if (/^AxClass$/i.test(dir.name)) {
                const declaration = classDeclaration(path.join(folder, file.name));
                const match = target.exec(declaration);
                if (match) {
                    const base = match[2].toLowerCase();
                    const index = name.toLowerCase().indexOf(base);
                    const format = index < 0 ? null : name.slice(0, index) + '{0}' + name.slice(index + base.length);
                    samples[match[1].toLowerCase()].set(name, format);
                    continue;
                }
                if (/\bExtensionOf\s*\(/i.test(declaration) || /_Extension$/i.test(name)) continue;
            }
            samples.prefix.set(name, /^(?:[A-Z][A-Z0-9]+|[A-Z][a-z]+)(?:_|(?=[A-Z][a-z]))/.exec(name)?.[0]);
        }
    }

    const result = {};
    for (const [kind, names] of Object.entries(samples)) {
        const counts = new Map();
        for (const [example, value] of names) {
            if (!value) continue;
            if (!counts.has(value)) counts.set(value, { value, count: 0, total: names.size, example });
            counts.get(value).count++;
        }
        const top = [...counts.values()].sort((a, b) => b.count - a.count).slice(0, 2);
        if (!top.length) continue;
        const best = top[0];
        if (best.count >= 3 && best.count / best.total >= 0.7) result[kind] = best;
        else uncertain[kind] = top;
    }
    return result;
}
