import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
import { TextDocument } from 'vscode-languageserver-textdocument';
const descriptors = [
  {id:'command_palette.open', title:'Open Command Palette', fields:{}},
  {id:'pane.rename', title:'Rename Pane', fields:{title:{type:'string', required:true},pane_id:{type:'string'},workspace_tab_id:{type:'string'}}},
  {id:'pane.focus_in_slot', title:'Focus Pane in Slot', fields:{index:{type:'number', required:true},pane_id:{type:'string'},workspace_tab_id:{type:'string'}}}
];
const contexts=['Workspace','WorkspaceTab','TerminalPane','SshPane','BrowserPane','FilePreviewPane','ChangesPane','GitPanel','FileTreePanel','SnippetsPanel','Composer','Settings','CommandPalette'];
const branches = [{type:'null',description:'Disable this shortcut.'}];
for (const d of descriptors) {
 const required=Object.keys(d.fields).filter(k=>d.fields[k].required);
 const properties=Object.fromEntries(Object.entries(d.fields).map(([k,v])=>[k,{type:v.type}]));
 if (!required.length) branches.push({type:'string',const:d.id,description:d.title});
 branches.push({type:'array',description:d.title,minItems:2,maxItems:2,additionalItems:false,
  items:[{type:'string',const:d.id},{type:'object',properties,required,additionalProperties:false}]});
}
const schema={$schema:'http://json-schema.org/draft-07/schema#',type:'array',items:{type:'object',required:['context','bindings'],properties:{context:{type:'string',enum:contexts},bindings:{type:'object',additionalProperties:{oneOf:branches}}}}};

const tupleBranches=branches.filter(b=>b.type==='array');
const tupleSchema={type:'array',minItems:2,maxItems:2,additionalItems:false,
 items:[{type:'string',oneOf:descriptors.map(d=>({const:d.id,description:d.title}))},{type:'object'}],
 allOf:tupleBranches.map(b=>({if:{items:[{const:b.items[0].const}],minItems:1},then:{items:[{},b.items[1]]}}))};
schema.items.properties.bindings.additionalProperties={oneOf:[
 {type:'string',oneOf:branches.filter(b=>b.type==='string')},
 tupleSchema,
 {type:'null',description:'Disable this shortcut.'}
]};

const validations = {
 empty:['[]',true], comments:['// example\n[{"context":"Workspace","bindings":{"cmd-p":"command_palette.open"}}]',true],
 disabled:['[{"context":"Workspace","bindings":{"cmd-t":null}}]',true],
 tuple:['[{"context":"Workspace","bindings":{"cmd-r":["pane.rename",{"title":"Work"}]}}]',true],
 leader:['[{"context":"TerminalPane","bindings":{"<leader> w c":"command_palette.open"}}]',true],
 ignoredGroupField:['[{"context":"Workspace","ignored":true,"bindings":{}}]',true],
 unknownAction:['[{"context":"Workspace","bindings":{"cmd-t":"unknown.action"}}]',false],
 unknownContext:['[{"context":"Oops","bindings":{}}]',false],
 missingRequired:['[{"context":"Workspace","bindings":{"cmd-r":["pane.rename",{}]}}]',false],
 requiredActionAsString:['[{"context":"Workspace","bindings":{"cmd-r":"pane.rename"}}]',false],
 wrongType:['[{"context":"WorkspaceTab","bindings":{"ctrl-1":["pane.focus_in_slot",{"index":"1"}]}}]',false],
 unknownPayload:['[{"context":"Workspace","bindings":{"cmd-r":["pane.rename",{"title":"Work","index":2}]}}]',false],
 extraTupleItem:['[{"context":"Workspace","bindings":{"cmd-r":["pane.rename",{"title":"Work"},0]}}]',false]
};
const completions={
 emptyTuple:'[{"context":"Workspace","bindings":{"cmd-r":[¦]}}]',
 tupleWithoutPayload:'[{"context":"Workspace","bindings":{"cmd-r":["¦"]}}]',

 context:'[{"context":"¦","bindings":{}}]',
 simpleAction:'[{"context":"Workspace","bindings":{"cmd-p":"¦"}}]',
 tupleAction:'[{"context":"Workspace","bindings":{"cmd-r":["¦",{}]}}]',
 renameFields:'[{"context":"Workspace","bindings":{"cmd-r":["pane.rename",{¦}]}}]',
 slotFields:'[{"context":"WorkspaceTab","bindings":{"ctrl-1":["pane.focus_in_slot",{¦}]}}]'
};
const results={};
for(const [moduleName,version] of [['vscode-json-languageservice','5.7.2'],['jsonls-next','6.0.0-next.3']]) {
 const {getLanguageService}=await import(moduleName);
 const ls=getLanguageService({});
 ls.configure({validate:true,allowComments:true,schemas:[{uri:'file:///research/ibudo-keymap.schema.json',fileMatch:['**/ibudo/keymap.jsonc'],schema}]});
 const out={version,validations:{},completions:{}};
 for(const [name,[text,expected]] of Object.entries(validations)) {
  const doc=TextDocument.create('file:///research/ibudo/keymap.jsonc','jsonc',1,text);
  const diagnostics=await ls.doValidation(doc,ls.parseJSONDocument(doc));
  out.validations[name]={accepted:diagnostics.length===0,messages:diagnostics.map(d=>d.message)};
  assert.equal(diagnostics.length===0,expected,`${version} ${name}`);
 }
 for(const [name,marked] of Object.entries(completions)) {
  const offset=marked.indexOf('¦'),text=marked.replace('¦','');
  const doc=TextDocument.create('file:///research/ibudo/keymap.jsonc','jsonc',1,text);
  const response=await ls.doComplete(doc,doc.positionAt(offset),ls.parseJSONDocument(doc));
  out.completions[name]=response.items.map(i=>({label:i.label,insert:i.textEdit?.newText??i.insertText,documentation:i.documentation}));
 }
 for (const name of ['emptyTuple','tupleWithoutPayload']) assert.deepEqual(out.completions[name].map(i=>i.label).sort(), descriptors.map(d=>JSON.stringify(d.id)).sort());
 assert.ok(out.completions.simpleAction.some(i=>i.label==='\"command_palette.open\"'));
 assert.equal(out.completions.context.length,13);
 assert.deepEqual(out.completions.tupleAction.map(i=>i.label).sort(), descriptors.map(d=>JSON.stringify(d.id)).sort());
 assert.deepEqual(out.completions.renameFields.map(i=>i.label).sort(),['pane_id','title','workspace_tab_id']);
 assert.deepEqual(out.completions.slotFields.map(i=>i.label).sort(),['index','pane_id','workspace_tab_id']);
 results[version]=out;
}
await fs.writeFile(new URL('./recommended.schema.json',import.meta.url),JSON.stringify(schema,null,2)+'\n');
await fs.writeFile(new URL('./recommended-results.json',import.meta.url),JSON.stringify(results,null,2)+'\n');
console.log(JSON.stringify(results,null,2));
