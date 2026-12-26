import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { inferNaming } from './infer-naming.mjs';

const settings = {
    prefix: 'EXTENSION_PREFIX',
    element: 'EXTENSION_ELEMENT_NAME_FORMAT',
    table: 'EXTENSION_CLASS_NAME_FORMAT_TABLE',
    form: 'EXTENSION_CLASS_NAME_FORMAT_FORM',
    class: 'EXTENSION_CLASS_NAME_FORMAT',
};
const read = file => JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
const directory = dir => fs.lstatSync(dir, { throwIfNoEntry: false })?.isDirectory();

function validate(kind, value) {
    const pattern = kind === 'prefix' ? /^(?:[a-z_]\w*|-)$/i
        : kind === 'element' ? /^\{0\}\.[a-z_]\w*$/i : /^(?:[a-z_]\w*)?\{0\}\w*$/i;
    if (!Object.hasOwn(settings, kind) || typeof value !== 'string' || value.length > 128 || !pattern.test(value)) {
        throw new Error('Invalid naming rule for ' + kind + '. Use a prefix or a format with one {0} placeholder.');
    }
}

// Read only source folders that belong to writable packages in this workspace.
// A new model can have a descriptor but no object folder yet.
function findSource(dir, model) {
    const cfg = read(path.join(dir, 'client.json'));
    const readOnly = [].concat(cfg.readOnly ?? []).map(p => p.toLowerCase());
    const root = path.join(dir, 'src', 'Metadata');
    if (!directory(path.join(dir, 'src')) || !directory(root)) return;
    for (const pkg of [].concat(cfg.packages ?? [])) {
        if (readOnly.includes(pkg.toLowerCase()) || !/^[\w-]+(?:[. ][\w-]+)*$/.test(pkg)) continue;
        const folder = path.join(root, pkg);
        const descriptors = path.join(folder, 'Descriptor');
        if (!directory(folder) || !directory(descriptors)) continue;
        for (const item of fs.readdirSync(descriptors, { withFileTypes: true })) {
            if (!item.isFile() || !/\.xml$/i.test(item.name)) continue;
            const xml = fs.readFileSync(path.join(descriptors, item.name), 'utf8');
            if (/<(?:\w+:)?Name>([^<]+)<\//.exec(xml)?.[1].trim() === model) return path.join(folder, model);
        }
    }
}

function preferences(file, model, changes) {
    const stat = fs.lstatSync(file, { throwIfNoEntry: false });
    if (stat && !stat.isFile()) throw new Error('Expected a regular file at ' + file);
    const data = stat ? read(file) : { models: {} };
    if (!data.models || Array.isArray(data.models) || typeof data.models !== 'object') throw new Error('Invalid models in ' + file);
    const saved = Object.hasOwn(data.models, model) ? { ...data.models[model] } : {};
    const { reset = [], ...updates } = changes;
    if (!Array.isArray(reset) || reset.some(k => !Object.hasOwn(settings, k))) throw new Error('Unknown naming rule to reset.');
    for (const kind of reset) delete saved[kind];
    Object.assign(saved, updates);
    for (const [kind, value] of Object.entries(saved)) validate(kind, value);
    if (Object.keys(changes).length) {
        data.models[model] = saved;
        const temp = file + '.' + randomUUID();
        try {
            fs.writeFileSync(temp, JSON.stringify(data, null, 2) + '\n', { flag: 'wx' });
            fs.renameSync(temp, file);
        } finally { fs.rmSync(temp, { force: true }); }
    }
    return saved;
}

function evidence({ value, count, total, example }) {
    return value + ' (' + count + '/' + total + ', e.g. ' + example + ')';
}

// Only explicit user decisions survive a reopen. Inference follows the current branch.
export function selectNaming(dir, requested, changes = {}) {
    const { workspace } = read(path.join(dir, 'mcp', 'd365fo-mcp.json'));
    const models = [].concat(workspace.models ?? []);
    const model = requested ?? workspace.modelName;
    if (typeof model !== 'string' || !models.includes(model) || !/^[\w-]+(?:[. ][\w-]+)*$/.test(model) || model === '__proto__') {
        throw new Error('Select a writable model from ' + models.join(', '));
    }
    const source = findSource(dir, model);
    if (!source) throw new Error('No writable descriptor for ' + model + '. Run prepare_client first.');
    const uncertain = {};
    const inferred = inferNaming(source, uncertain);
    const saved = preferences(path.join(dir, 'naming.json'), model, changes);
    const env = { D365FO_MODEL_NAME: model };
    const rules = {};
    const lines = ['Writable models: ' + models.join(', ') + '. Naming for ' + model + ':'];
    for (const [kind, key] of Object.entries(settings)) {
        const value = saved[kind] ?? inferred[kind]?.value;
        if (value) {
            validate(kind, value);
            rules[kind] = value;
            if (kind === 'prefix' && value === '-') env.EXTENSION_PREFIX_SOURCE = 'none';
            else env[key] = value;
            lines.push('  ' + kind + ' = ' + (saved[kind] ? value + ' (user)' : evidence(inferred[kind])));
        } else {
            const options = uncertain[kind]?.map(evidence).join(' or ') ?? 'no examples';
            lines.push('  ' + kind + ' undecided (' + options + ')');
        }
    }
    if (env.EXTENSION_PREFIX) env.EXTENSION_PREFIX_SOURCE = 'config';
    lines.push('Use model_naming before prepare to switch models or save a user choice. Ask only when creating an object that needs an undecided rule.');
    return { model, rules, env, description: lines.join('\n') };
}

// The upstream writer merges nested parameters and can create objects within a batch edit.
export function checkCreation(profile, tool, args) {
    const input = { ...args, ...args.params };
    const edit = tool === 'd365fo_file' && args.action === 'modify';
    const create = tool === 'd365fo_file' && args.action === 'create';
    if (!edit && !create && !(tool === 'generate_object' && input.mode === 'scaffold')) return;
    for (const op of [input, ...input.operations ?? []]) {
        const model = op.params?.modelName ?? op.modelName;
        if (model && model !== profile.model) {
            throw new Error('Select ' + model + ' with model_naming before prepare, then retry with a fresh token.');
        }
    }
    const type = input.objectType;
    if (edit || !type || type === 'model-descriptor') return;
    const source = input.sourceCode ?? input.xmlContent ?? '';
    const target = /\[\s*ExtensionOf\s*\(\s*(\w+)Str\s*\(/i.exec(source)?.[1];
    let kind = type.endsWith('-extension') ? 'element' : 'prefix';
    if (type === 'class' && target) throw new Error('Use objectType "class-extension" for an ExtensionOf class so its naming rule applies.');
    if (type === 'class-extension') {
        kind = (target ?? input.properties?.baseObjectType ?? '').toLowerCase();
        if (!['class', 'table', 'form'].includes(kind)) return; // the upstream tool handles other extension targets
    }
    if (!profile.rules[kind]) {
        throw new Error('Before creating this object, ask the user for the ' + kind + ' naming rule for ' + profile.model +
            '. Show an example. Save their answer with model_naming, then run prepare again.\n' + profile.description);
    }
}
