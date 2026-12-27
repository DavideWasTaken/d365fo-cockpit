import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { withClientReferences } from '../mcp/custom-references.mjs';

function fixture(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cockpit-xref-'));
    t.after(() => {
        if (fs.realpathSync(dir) === dir && path.dirname(dir) === os.tmpdir()) fs.rmSync(dir, { recursive: true });
    });
    fs.mkdirSync(path.join(dir, 'data'));
    const database = path.join(dir, 'data', 'references.db');
    const db = new DatabaseSync(database);
    db.exec(`
        CREATE TABLE Modules(Id INTEGER PRIMARY KEY, Module TEXT);
        CREATE TABLE Names(Id INTEGER PRIMARY KEY, Path TEXT, ModuleId INTEGER);
        CREATE TABLE "References"(SourceId INTEGER, TargetId INTEGER, Kind INTEGER, Line INTEGER, "Column" INTEGER);
        CREATE INDEX NamesPath ON Names(Path COLLATE NOCASE);
        CREATE INDEX ReferencesTarget ON "References"(TargetId);
        CREATE INDEX ReferencesSource ON "References"(SourceId);
        INSERT INTO Modules VALUES (1,'Standard'),(2,'Shop'),(3,'Read Only');
        INSERT INTO Names VALUES
            (1, '/Tables/Order_Log/Methods/find', 1),
            (2, '/Classes/System/Methods/process', 1),
            (3, '/Classes/ShopOrder/Methods/save', 2),
            (4, '/Classes/Vendor/Methods/load', 3),
            (5, 'Form/CustomForm/FormDataSourceRoot/Order_Log', 2),
            (6, '/Tables/Order_Log/Fields/Account_Id', 1),
            (7, '/Tables/Order_Log', 1),
            (8, '/Classes/Order_Log/Methods/find', 1),
            (9, '/Tables/OrderXLog/Methods/find', 1),
            (10, '/TableExtensions/Order_Log.Shop/Fields/Account_Id', 2),
            (11, '/TableExtensions/Order_Log.Shop/Fields/AccountXId', 2),
            (12, '/Forms/OrderForm/DataSources/Orders/Methods/refresh', 1),
            (13, '/Classes/Shop_Extension/Methods/getExtra', 2),
            (14, 'Table/Order_Log', 1),
            (15, 'TableExtension/Order_Log.Shop/TableFieldString/Account_Id', 2);
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<600)
            INSERT INTO "References" SELECT 2,1,1,i,1 FROM n;
        INSERT INTO "References" VALUES
            (3,1,1,21,3),(4,1,1,24,7),(5,14,2,0,0),(5,15,2,0,0),(3,13,1,27,6),
            (3,6,2,31,9),(3,7,2,35,3),(3,8,1,50,2),(4,9,1,81,1),
            (4,10,2,32,1),(3,11,2,33,1),(3,12,1,78,2),(3,12,1,81,3);
    `);
    db.close();
    const symbols = new DatabaseSync(path.join(dir, 'data', 'xpp-metadata.db'));
    symbols.exec(`
        CREATE TABLE symbols(type TEXT, model TEXT, name TEXT COLLATE NOCASE, parent_name TEXT);
        INSERT INTO symbols VALUES ('table','Standard','Order_Log',NULL),('class','Shop','Shop_Extension',NULL),
            ('method','Shop','getExtra','Shop_Extension');
        CREATE TABLE extension_metadata(base_object_name TEXT, extension_type TEXT, extension_name TEXT, added_methods TEXT);
        INSERT INTO extension_metadata VALUES ('Order_Log','class-extension','Shop_Extension','["getExtra"]');
    `);
    symbols.close();
    fs.writeFileSync(path.join(dir, 'd365fo-mcp.json'), JSON.stringify({ environment: { customModels: ['Shop', 'Read Only'] } }));
    return { dir, database };
}

const original = { content: [{ type: 'text', text: '# References\n_Source: xref SQLite file (export)_' }], _meta: { ok: true } };
async function customReferences({ dir, ...args }) {
    const reply = await withClientReferences(original, args, dir);
    if (reply === original) return '';
    assert.deepEqual(reply.content.slice(1), original.content);
    assert.deepEqual(reply._meta, original._meta);
    return reply.content[0].text;
}

test('filter source modules before sampling and count occurrences across writable and read-only packages', async t => {
    const args = { ...fixture(t), targetName: '/Tables/Order_Log/Methods/find' };
    const before = fs.readFileSync(args.database);
    const all = await customReferences(args);
    assert.match(all, /2 occurrences/);
    assert.match(all, /ShopOrder.*21:3/);
    assert.match(all, /Read Only.*Vendor.*24:7/);
    assert.doesNotMatch(all, /System|CustomForm/);
    const one = await customReferences({ ...args, limit: 1 });
    assert.match(one, /2 occurrences/);
    assert.equal(one.match(/^- /gm).length, 1);
    assert.deepEqual(fs.readFileSync(args.database), before);
    assert.deepEqual(fs.readdirSync(path.dirname(args.database)).sort(), ['references.db', 'xpp-metadata.db']);
});

test('respect member kinds, owners and AOT containers, including fields added by extensions', async t => {
    const args = fixture(t);
    const search = (targetName, targetType, ownerName) => customReferences({ ...args, targetName, targetType, ownerName });
    const qualified = await search('Order_Log::find()', 'method');
    assert.match(qualified, /2 occurrences/);
    assert.equal(await search('find', 'method', 'order_log'), qualified);
    assert.match(await search('Order_Log.Account_Id', 'field'), /3 occurrences/);
    assert.match(await search('Order_Log', 'table'), /5 occurrences/);
    assert.match(await search('Order_Log', 'table'), /Form\/CustomForm/);
    assert.match(await search('Order_Log', 'class'), /1 occurrence\b/);
    const calls = await search('OrderForm.Orders.refresh', 'method');
    assert.match(calls, /2 occurrences/);
    assert.match(calls, /ShopOrder.*78:2/);
    assert.match(calls, /ShopOrder.*81:3/);
    assert.equal(await search('Order_Log.Account_Id', 'method'), '');
    assert.equal(await search('Order_Log.find', 'field'), '');
    assert.match(await search('Order_Log.getExtra', 'method'), /Shop_Extension.*getExtra/);
    assert.match(await search('getExtra', 'method'), /ShopOrder.*27:6/);
    assert.equal(await search('Order_Log', 'unknown'), '');
    assert.equal(await search("Order_Log' OR 1=1 --", 'table'), '');
});

test('explicit AOT paths use the same targets as the installed provider', async t => {
    const args = fixture(t);
    const search = (targetName, targetType) => customReferences({ ...args, targetName, targetType });
    assert.match(await search('/Tables/order_log/Fields/account_id', 'field'), /3 occurrences/);
    assert.match(await search('/classes/order_log', 'class'), /1 occurrence\b/);
    assert.match(await search('/TableExtensions/Order_Log.Shop/Fields/Account_Id', 'field'), /Vendor.*32:1/);
    assert.equal(await search('/Tables/Order_Log/Methods/find', 'unknown'), '');
    assert.equal(await search('.Order_Log', 'class'), '');
});

test('preserve failures and fallback replies and never use caller-supplied packages or database', async t => {
    const args = { ...fixture(t), targetName: 'Order_Log', targetType: 'class' };
    const fallback = { content: [{ type: 'text', text: '_Source: name-based index scan' }] };
    assert.equal(await withClientReferences(fallback, args, args.dir), fallback);
    const failure = { ...original, isError: true };
    assert.equal(await withClientReferences(failure, args, args.dir), failure);
    assert.match(await customReferences({ ...args, database: args.database + '.absent', packages: ['Standard'] }), /ShopOrder/);
    assert.equal(await customReferences({ ...args, targetName: 'OrderXLog', targetType: 'table', limit: 0 }), '');
    assert.equal(await customReferences({ ...args, targetName: 'Missing' }), '');
    fs.unlinkSync(args.database);
    assert.equal(await customReferences(args), '');
    assert.equal(fs.existsSync(args.database), false);
});
