import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { selectNaming, checkCreation } from '../mcp/naming.mjs';

function example(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cockpit-naming-'));
    t.after(() => {
        if (fs.realpathSync(dir) === dir && path.dirname(dir) === os.tmpdir()) fs.rmSync(dir, { recursive: true });
    });
    fs.mkdirSync(path.join(dir, 'mcp'));
    fs.writeFileSync(path.join(dir, 'mcp', 'd365fo-mcp.json'), JSON.stringify({
        workspace: { models: ['Commerce', 'Delivery'], modelName: 'Commerce' },
    }));
    fs.writeFileSync(path.join(dir, 'client.json'), JSON.stringify({ packages: ['Vendor', 'Shop'], readOnly: ['Vendor'] }));
    for (const [pkg, model] of [['Shop', 'Commerce'], ['Shop', 'Delivery'], ['Vendor', 'External']]) {
        const base = path.join(dir, 'src', 'Metadata', pkg);
        fs.mkdirSync(path.join(base, 'Descriptor'), { recursive: true });
        fs.writeFileSync(path.join(base, 'Descriptor', model + '.xml'), '<AxModelInfo><Name>' + model + '</Name></AxModelInfo>');
        fs.mkdirSync(path.join(base, model, 'AxTable'), { recursive: true });
    }
    return dir;
}

const create = { action: 'create', objectType: 'table', objectName: 'ABCOrder' };

test('only ask at creation, then keep the answer separate per model and client', t => {
    const dir = example(t);
    const file = path.join(dir, 'naming.json');
    const empty = selectNaming(dir);
    assert.equal(empty.model, 'Commerce');
    assert.match(empty.description, /Delivery/);
    assert.equal(fs.existsSync(file), false);
    checkCreation(empty, 'd365fo_file', { ...create, action: 'modify' });
    checkCreation(empty, 'generate_object', { mode: 'pattern' });
    assert.throws(() => checkCreation(empty, 'd365fo_file', create), /ask.*prefix/i);
    assert.throws(() => checkCreation(empty, 'generate_object', { mode: 'scaffold', objectType: 'form' }), /prefix/i);
    selectNaming(dir, 'Commerce', { prefix: 'ABC' });
    const saved = selectNaming(dir);
    assert.equal(saved.env.EXTENSION_PREFIX, 'ABC');
    checkCreation(saved, 'd365fo_file', create);
    assert.throws(() => checkCreation(saved, 'd365fo_file', { ...create, params: { modelName: 'Delivery' } }), /model_naming/);
    assert.throws(() => checkCreation(saved, 'd365fo_file', { ...create, objectType: 'table-extension' }), /element/);
    selectNaming(dir, 'Delivery', { prefix: 'XYZ' });
    assert.equal(selectNaming(dir).env.EXTENSION_PREFIX, 'ABC');
    assert.equal(selectNaming(dir, 'Delivery').env.EXTENSION_PREFIX, 'XYZ');
    assert.equal(selectNaming(example(t)).env.EXTENSION_PREFIX, undefined);
    assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')).models.Commerce, { prefix: 'ABC' });
    assert.equal(selectNaming(dir, 'Commerce', { reset: ['prefix'] }).env.EXTENSION_PREFIX, undefined);
});

test('use the format for the correct extension kind and reject invalid settings before saving', t => {
    const dir = example(t);
    const fmt = { table: 'ABC{0}Tbl_Extension', element: '{0}.ABCExtension' };
    const chosen = selectNaming(dir, 'Commerce', fmt);
    assert.equal(chosen.env.EXTENSION_CLASS_NAME_FORMAT_TABLE, fmt.table);
    assert.equal(chosen.env.EXTENSION_ELEMENT_NAME_FORMAT, fmt.element);
    const coc = { action: 'create', objectType: 'class-extension', sourceCode: '[ExtensionOf(tableStr(SalesTable))]' };
    checkCreation(chosen, 'd365fo_file', coc);
    assert.throws(() => checkCreation(chosen, 'd365fo_file', { ...coc, sourceCode: '[ExtensionOf(formStr(SalesTable))]' }), /form/);
    assert.throws(() => selectNaming(dir, 'External', fmt), /writable/);
    for (const bad of [{ prefix: '../bad' }, { element: 'Foo' }, { class: '{0}{0}' }, { table: 'wrong format' }, { reset: ['evil'] }]) {
        assert.throws(() => selectNaming(dir, 'Commerce', bad));
    }
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'naming.json'), 'utf8')).models.Commerce, fmt);
});

test('keep unprefixed models explicit and reject model changes within a write', t => {
    const selected = selectNaming(example(t), 'Commerce', { prefix: '-' });
    assert.equal(selected.env.EXTENSION_PREFIX_SOURCE, 'none');
    checkCreation(selected, 'd365fo_file', create);
    const modify = { action: 'modify', modelName: 'Commerce', operation: 'add-field' };
    checkCreation(selected, 'd365fo_file', modify);
    assert.throws(() => checkCreation(selected, 'd365fo_file', { ...modify, modelName: 'Delivery' }), /model_naming/);
    assert.throws(() => checkCreation(selected, 'd365fo_file', {
        ...modify, operations: [{ operation: 'add-field', modelName: 'Delivery' }],
    }), /model_naming/);
});

test('extension class creation uses the extension writer and its target-specific rule', t => {
    const selected = selectNaming(example(t), 'Commerce', { table: 'ABC{0}Tbl_Extension' });
    assert.throws(() => checkCreation(selected, 'd365fo_file', {
        ...create, objectType: 'class', sourceCode: '[ExtensionOf(tableStr(SalesTable))]',
    }), /class-extension/);
});

test('relearn from source, keep only explicit preferences and revert to inference on reset', t => {
    const dir = example(t);
    const tables = path.join(dir, 'src', 'Metadata', 'Shop', 'Commerce', 'AxTable');
    for (const name of ['Order', 'Invoice', 'Shipment', 'Product', 'Line']) {
        fs.writeFileSync(path.join(tables, 'ABC' + name + '.xml'), '<AxTable/>');
    }
    const inferred = selectNaming(dir);
    assert.equal(inferred.env.EXTENSION_PREFIX, 'ABC');
    assert.equal(fs.existsSync(path.join(dir, 'naming.json')), false);
    selectNaming(dir, 'Commerce', { prefix: 'XYZ' });
    assert.equal(selectNaming(dir).env.EXTENSION_PREFIX, 'XYZ');
    assert.equal(selectNaming(dir, 'Commerce', { reset: ['prefix'] }).env.EXTENSION_PREFIX, 'ABC');
});
