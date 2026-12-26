import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { inferNaming } from '../mcp/infer-naming.mjs';

function fixture(t) {
    const temp = fs.realpathSync(os.tmpdir());
    const root = fs.mkdtempSync(path.join(temp, 'cockpit-naming-'));
    const links = [];
    t.after(() => {
        assert.equal(fs.realpathSync(root), root);
        assert.equal(path.dirname(root), temp);
        for (const link of links) fs.unlinkSync(link);
        fs.rmSync(root, { recursive: true });
    });
    const model = path.join(root, 'Model');
    fs.mkdirSync(model);
    function add(type, name, declaration = '') {
        const dir = path.join(model, 'Ax' + type);
        fs.mkdirSync(dir, { recursive: true });
        fs.writeFileSync(path.join(dir, name + '.xml'),
            '<AxClass><SourceCode><Declaration><![CDATA[' + declaration + ']]></Declaration></SourceCode></AxClass>');
    }
    function link(target, alias) {
        fs.symlinkSync(target, alias, 'junction');
        links.push(alias);
    }
    return { root, model, add, link };
}

test('separates objects, metadata extensions and the three X++ targets', (t) => {
    const { model, add } = fixture(t);
    for (const base of ['Invoice', 'Ledger', 'Vendor']) {
        add('Table', 'ABC' + base);
        add('FormExtension', base + '.ABCExtension');
        add('Class', 'ABC' + base + 'Dbt_Extension', '[ExtensionOf(tableStr(' + base + '))]');
        add('Class', 'New' + base + 'Frm_Extension', '[ExtensionOf( FORMSTR( ' + base + ' ) )]');
        add('Class', base + '_Plugin_Extension', '[extensionOf(classStr(' + base + '))]');
        add('Class', 'Old' + base + 'DS_Extension', '[ExtensionOf(formDataSourceStr(' + base + ', Lines))]');
        add('Class', 'Old' + base + 'Ctrl_Extension', '[ExtensionOf(formControlStr(' + base + ', Amount))]');
        add('Table', 'Other' + base + 'Staging');
        add('LabelFile', 'Unknown' + base);
    }
    add('Class', 'OldInvoice_Extension', '[ExtensionOf(tableStr(Invoice))]');
    add('TableExtension', 'SalesLine.Other');
    add('Class', 'OtherReport', 'class OtherReport {}');
    const uncertain = {};
    assert.deepEqual(inferNaming(model, uncertain), {
        prefix: { value: 'ABC', count: 3, total: 4, example: 'ABCInvoice' },
        element: { value: '{0}.ABCExtension', count: 3, total: 4, example: 'Invoice.ABCExtension' },
        table: { value: 'ABC{0}Dbt_Extension', count: 3, total: 4, example: 'ABCInvoiceDbt_Extension' },
        form: { value: 'New{0}Frm_Extension', count: 3, total: 3, example: 'NewInvoiceFrm_Extension' },
        class: { value: '{0}_Plugin_Extension', count: 3, total: 3, example: 'Invoice_Plugin_Extension' },
    });
    assert.deepEqual(uncertain, {});
});

test('conflicting or sparse evidence is available separately, limited to the top two', (t) => {
    const { model, add } = fixture(t);
    for (const name of ['ABCInvoice', 'ABCLedger', 'ABCOrder', 'XYZInvoice', 'XYZLine', 'OldTable']) add('Table', name);
    add('Class', 'ABCItem_Extension', '[ExtensionOf(tableStr(Item))]');
    add('Class', 'ABCLine_Extension', '[ExtensionOf(tableStr(Line))]');
    const uncertain = {};
    assert.deepEqual(inferNaming(model, uncertain), {});
    assert.deepEqual(uncertain, {
        prefix: [
            { value: 'ABC', count: 3, total: 6, example: 'ABCInvoice' },
            { value: 'XYZ', count: 2, total: 6, example: 'XYZInvoice' },
        ],
        table: [{ value: 'ABC{0}_Extension', count: 2, total: 2, example: 'ABCItem_Extension' }],
    });
});

test('recognizes PascalCase and skips links outside the model', (t) => {
    const { model, root, add, link } = fixture(t);
    for (const name of ['AcmeInvoice', 'AcmeLedger', 'AcmeOrder']) add('Class', name);
    add('Class', 'OtherInvoice_Extension', '// [ExtensionOf(formStr(Invoice))]');
    const outside = path.join(root, 'Other');
    fs.mkdirSync(outside);
    for (const name of ['OtherInvoice', 'OtherLedger', 'OtherOrder']) fs.writeFileSync(path.join(outside, name + '.xml'), '');
    link(outside, path.join(model, 'AxTable'));
    assert.deepEqual(inferNaming(model), { prefix: { value: 'Acme', count: 3, total: 3, example: 'AcmeInvoice' } });
    assert.deepEqual(inferNaming(path.join(model, 'AxTable')), {});
    const tables = path.join(outside, 'Nested', 'AxTable');
    fs.mkdirSync(tables, { recursive: true });
    for (const name of ['XYZInvoice', 'XYZLine', 'XYZOrder']) fs.writeFileSync(path.join(tables, name + '.xml'), '');
    link(outside, path.join(root, 'Alias'));
    assert.deepEqual(inferNaming(path.join(root, 'Alias', 'Nested')), {});
    assert.deepEqual(inferNaming(path.join(model, 'Missing')), {});
});

test('preserves a separator that is part of the prefix', t => {
    const { model, add } = fixture(t);
    for (const suffix of ['Order', 'Invoice', 'Shipment']) add('Table', 'ABC_' + suffix);
    assert.equal(inferNaming(model).prefix.value, 'ABC_');
});

test('duplicate names and malformed identifiers do not establish a convention', (t) => {
    const { model, add } = fixture(t);
    for (const type of ['Form', 'Table', 'MenuItemDisplay']) add(type, 'XYZHeader');
    for (const name of ['XYZOne bad', 'XYZTwo.bad', 'XYZThree-2']) add('Table', name);
    assert.deepEqual(inferNaming(model), {});
});

test('only class declaration attributes count, including namespaced XML and mixed-case references', (t) => {
    const { model, add } = fixture(t);
    for (const name of ['Invoice', 'Ledger', 'Order']) {
        add('Class', name + '_X_Extension');
        const declaration = '[ExtensionOf(classStr(' + name.toLowerCase() + '))]';
        const xml = '<a:AxClass xmlns:a="urn:metadata"><a:SourceCode><a:Declaration><![CDATA[' +
            declaration + ']]></a:Declaration><a:Methods><a:Source>[ExtensionOf(tableStr(' + name +
            '))]</a:Source></a:Methods></a:SourceCode></a:AxClass>';
        fs.writeFileSync(path.join(model, 'AxClass', name + '_X_Extension.xml'), xml);
    }
    assert.deepEqual(inferNaming(model), {
        class: { value: '{0}_X_Extension', count: 3, total: 3, example: 'Invoice_X_Extension' },
    });
});
