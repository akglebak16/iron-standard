const assert = require('node:assert/strict');
const { analyze, tokens, structureIssues, manifestIssues, contractChangeIssues, ignoredSourceIssues, documentationIssues, covers } = require('./architecture.cjs');
const manifest = {modules:[
  {name:'a',prefix:'core/a/',allowed:['b'],public:['core/a/api/']},
  {name:'b',prefix:'core/b/',allowed:[],public:['core/b/api/']},
  {name:'view',prefix:'apps/',allowed:['a'],public:['apps/']},
  {name:'io',prefix:'adapters/',allowed:['a'],public:['adapters/']}
]};
function check(sources, rule) {
  const issues = analyze(new Map(Object.entries(sources)), manifest);
  assert(issues.some(i=>i.rule===rule), `Checker missed ${rule}: ${JSON.stringify(issues)}`);
}
check({'core/a/x.gd':`const B = preload('res://core/b/private.gd')`, 'core/b/private.gd':'extends RefCounted'},'private-api');
check({'core/a/x.gd':`const B = preload('res://core/a/helper.gd')`, 'core/a/helper.gd':`const IO = preload('res://adapters/io.gd')`, 'adapters/io.gd':'extends RefCounted'},'transitive-direction');
check({'core/a/x.gd':`const B = preload('res://core/a/helper.gd')`, 'core/a/helper.gd':`const IO = preload('res://legacy/io.gd')`, 'legacy/io.gd':'extends RefCounted\nvar file = FileAccess.open("data", 1)'},'transitive-impurity');
check({'core/a/x.gd':'var object = Resource.new()'},'pure-core');
check({'apps/x.tscn':'[ext_resource path="res://core/b/private.gd"]', 'core/b/private.gd':'extends RefCounted'},'module-dependency');
check({'core/a/x.gd':`const B = preload('uid://abcd')`, 'core/b/private.gd':'extends RefCounted', 'core/b/private.gd.uid':'uid://abcd'},'private-api');
check({'core/a/x.gd':'extends Sprite2D'},'pure-core');
check({'core/a/x.gd':'var main = Engine.get_main_loop()'},'pure-core');
check({'core/a/x.gd':'var main = ClassDB.instantiate("Node")'},'pure-core');
check({'core/a/x.gd':'const Asset=preload("res://apps/icon.png")','apps/icon.png':''},'dependency-direction');
check({'core/a/x.gd':'const Extension=preload("uid://extension")','adapters/native.gdextension':'[configuration]','adapters/native.gdextension.uid':'uid://extension'},'dependency-direction');
check({'core/a/x.gd':'const Asset=preload("uid://image")','apps/icon.png':'','apps/icon.png.import':'[remap]\nuid="uid://image"'},'dependency-direction');
check({'core/a/x.gd':'const Data=preload("res://core/a/data.json")','core/a/data.json':'{}'},'transitive-impurity');
check({'core/a/x.gd':'const Sound=preload("res://apps/missing.ogg")'},'missing-reference');
check({'core/a/x.gd':'var main = ClassDB.instantiate("HiddenKernel")','adapters/hidden.cpp':'GDCLASS(HiddenKernel, RefCounted)'},'dependency-direction');
check({'apps/x.gd':'var main = ClassDB.instantiate("HiddenKernel")','core/b/private.cpp':'GDCLASS(HiddenKernel, RefCounted)'},'module-dependency');
check({'core/a/native.cpp':'#include <godot_cpp/variant/vector2.hpp>'},'native-purity');
check({'core/a/native.cpp':'#include <fstream>'},'native-purity');
check({'core/a/native.cpp':'static int world = 0;'},'mutable-static');
check({'core/a/native.cpp':'#include "../../b/private.hpp"','core/b/private.hpp':'#include <vector>'},'missing-reference');
check({'core/a/native.cpp':'#include "../b/private.hpp"','core/b/private.hpp':'#include <vector>'},'private-api');
check({'core/a/native.cpp':'#include "../../adapters/hidden.hpp"','adapters/hidden.hpp':'#include <godot_cpp/classes/node.hpp>'},'transitive-impurity');
assert.equal(analyze(new Map([['core/a/native.cpp','#include <vector>\n// godot::Node is forbidden, but this is a comment\nstatic int compute(int x) { return x; }']]),manifest).length,0);
check({'core/a/x.gd':'var t = Time.get_ticks_usec()'},'pure-core');
check({'core/a/x.gd':'OS.execute("helper", [])'},'pure-core');
check({'core/a/x.gd':'static var world = {}'},'mutable-static');
check({'core/a/one.gd.uid':'uid://duplicate','core/a/two.gd.uid':'uid://duplicate'},'duplicate-uid');
check({'core/a/one.gd':'class_name Same','core/a/two.gd':'class_name Same'},'duplicate-class');
check({'apps/x.gd':'assert(catalog.load_data())'},'assert-side-effect');
check({'apps/x.gd':'assert(service.initialize_required_content())'},'assert-side-effect');
check({'core/a/x.gd':'var actor = Node2D.new()'},'pure-core');
check({'core/a/x.gd':'extends Hidden', 'adapters/h.gd':'class_name Hidden\nextends RefCounted'},'dependency-direction');
check({'core/a/x.gd':`const B=preload('res://core/a/b.gd')`, 'core/a/b.gd':`const A=preload('res://core/a/x.gd')`},'dependency-cycle');
check({'core/a/x.gd':`const B=preload('uid://scene')`, 'apps/x.tscn':'[gd_scene format=3 uid="uid://scene"]'},'dependency-direction');
check({'core/a/api/x.gd':`const B=preload('res://core/b/api/y.gd')`, 'core/b/api/y.gd':`const A=preload('res://core/a/api/z.gd')`, 'core/a/api/z.gd':'extends RefCounted'},'module-cycle');
assert(analyze(new Map([['old/x.gd','extends RefCounted']]),{...manifest,forbiddenPaths:['old/']}).some(i=>i.rule==='retired-path'));
assert(structureIssues(new Set(['core']), {requiredDirectories:['core','runtime'],allowedRoots:['core','runtime']}).some(e=>e.includes('Missing required')));
assert(structureIssues(new Set(['core','rogue']), {requiredDirectories:['core'],allowedRoots:['core']}).some(e=>e.includes('Unknown root')));
assert.equal(tokens('# FileAccess\nvar x = "FileAccess"').filter(t=>!t.string&&t.value==='FileAccess').length,0);
assert.deepEqual(tokens('# comment\nvar text = """a\nb"""\n# next\nvar end = 1').filter(t=>t.value==='var').map(t=>t.line),[2,5]);
assert.equal(analyze(new Map([['core/a/api/x.gd','extends RefCounted\n# Input.get_tree()']]),manifest).length,0);
for (const source of ['var p = frame._render_positions', 'frame.get("_render_positions")[0] = Vector2.ZERO']) {
  assert(analyze(new Map([['apps/x.gd',source]]), {...manifest,reservedMembers:[{prefix:'_render_',writers:['core/a/api/writer.gd']}]}).some(i=>i.rule==='private-storage'));
}
const owned = {...manifest,modules:manifest.modules.map(m=>({...m,owner:m.name}))};
assert.deepEqual(manifestIssues(owned),[]);
assert(manifestIssues({...owned,modules:[...owned.modules,{name:'nested',owner:'nested',prefix:'core/a/nested/',allowed:[],public:[]}]}).some(e=>e.includes('Overlapping')));
assert(manifestIssues({...owned,modules:[...owned.modules,owned.modules[0]]}).some(e=>e.includes('Duplicate/missing')));
assert(manifestIssues({...owned,modules:owned.modules.map(m=>({...m,allowed:['unknown']}))}).some(e=>e.includes('Invalid allowed')));
assert(manifestIssues({...owned,modules:owned.modules.map(m=>({...m,public:['../internal.gd']}))}).some(e=>e.includes('Public entry')));
assert(manifestIssues(manifest).some(e=>e.includes('Missing module owner')));
assert(covers('core/a/api.gd','core/a/api.gd'));
assert(!covers('core/a/api.gd.internal.gd','core/a/api.gd'));
const exactPublic = {...manifest,modules:manifest.modules.map(m=>m.name==='b'?{...m,public:['core/b/api.gd']}:m)};
assert(analyze(new Map([['core/a/x.gd','const B=preload("res://core/b/api.gd.internal.gd")'],['core/b/api.gd.internal.gd','extends RefCounted']]),exactPublic).some(i=>i.rule==='private-api'));
assert.equal(contractChangeIssues([],false).length,0);
assert.equal(contractChangeIssues([],true).length,2);
assert.equal(contractChangeIssues(['docs/architecture/ADR-008.md'],true).length,1);
assert.equal(contractChangeIssues(['tests/integration/test_contract.gd'],true).length,1);
assert.equal(contractChangeIssues(['docs/architecture/ADR-008.md','tools/architecture.test.cjs'],true).length,0);
assert.deepEqual(ignoredSourceIssues(['']),[]);
assert(ignoredSourceIssues(['core/troops/data/catalog.gd'])[0].includes('ignored by Git'));
for(const source of ['var target_index = 4','unit.set("target_index", 4)']) {
 assert(analyze(new Map([['core/a/x.gd',source]]),{...manifest,retiredSymbols:[{prefix:'core/a/',names:['target_index']}]}).some(i=>i.rule==='retired-symbol'));
}
const docs = ['docs/README.md','docs/architecture/BLUEPRINT.md','docs/architecture/MIGRATION.md','docs/architecture/DEVELOPMENT.md'];
const docFixture = new Map(docs.map(f=>[f,'content']));
for (const entry of ['../AGENTS.md','../CLAUDE.md']) docFixture.set(entry,docs.map(f=>`godot/${f}`).join('\n'));
assert.deepEqual(documentationIssues(docFixture),[]);
assert(documentationIssues(new Map([...docFixture,['ARCHITECTURE.md','obsolete rules']])).some(e=>e.includes('Retired')));
assert(documentationIssues(new Map([...docFixture].filter(([f])=>!f.endsWith('BLUEPRINT.md')))).some(e=>e.includes('Missing canonical')));
assert(documentationIssues(new Map([...docFixture,['../CLAUDE.md','See old rules']])).some(e=>e.includes('CLAUDE.md must refer')));
const workerManifest={...manifest,isolatedWorkers:['adapters/worker.gd']};
for(const source of ['extends Node','var x = Input.is_key_pressed(1)','var scene = load("scene.tscn")','var r = Resource.new()']) {
  assert(analyze(new Map([['adapters/worker.gd',source]]),workerManifest).some(i=>i.rule==='worker-boundary'));
}
assert(analyze(new Map([
  ['adapters/worker.gd','const Helper=preload("res://core/a/api/helper.gd")'],
  ['core/a/api/helper.gd','const IO=preload("res://adapters/io.gd")'],
  ['adapters/io.gd','extends RefCounted']
]),workerManifest).some(i=>i.rule==='worker-boundary'));
assert(analyze(new Map(),workerManifest).some(i=>i.rule==='worker-boundary'));
assert.equal(analyze(new Map([['adapters/worker.gd','extends RefCounted\nvar clock = Time.get_ticks_usec\nvar thread = Thread.new()\nvar done = Semaphore.new()']]),workerManifest).length,0);
// ADR-026: the numbers of a moved rule stay in its owners; tests read them freely; the native phase needs its files.
const moraleRule = {rule:'battle-morale-check',adr:'ADR-026',phase:'reference',symbols:['MORALE_PANIC_LOSS'],
  owners:{reference:['core/a/config.gd','core/a/morale.gd'],native:['core/a/config.gd','core/a/morale.gd','core/a/native/morale_kernel.hpp']},
  checks:{reference:[],native:['tests/test_native_morale.gd']}};
const ruled = {...manifest,ruleOwners:[moraleRule]};
const ruleSources = {'core/a/config.gd':'const MORALE_PANIC_LOSS := 4.0','core/a/morale.gd':'var loss = Config.MORALE_PANIC_LOSS','tests/test_morale.gd':'var loss = Config.MORALE_PANIC_LOSS'};
assert.equal(analyze(new Map(Object.entries(ruleSources)),ruled).filter(i=>i.rule==='rule-owner').length,0);
assert(analyze(new Map(Object.entries({...ruleSources,'core/a/commander.gd':'var loss = Config.MORALE_PANIC_LOSS * 2'})),ruled).some(i=>i.rule==='rule-owner'&&i.file==='core/a/commander.gd'));
assert(analyze(new Map(Object.entries({...ruleSources,'core/a/native/other_kernel.hpp':'double loss = p[MORALE_PANIC_LOSS];'})),ruled).some(i=>i.rule==='rule-owner'&&i.file==='core/a/native/other_kernel.hpp'));
assert.equal(analyze(new Map(Object.entries({...ruleSources,'core/a/commander.gd':'# MORALE_PANIC_LOSS is the morale rule\nvar label = "MORALE_PANIC_LOSS"'})),ruled).filter(i=>i.rule==='rule-owner').length,0);
const nativeRule = {...manifest,ruleOwners:[{...moraleRule,phase:'native'}]};
assert(analyze(new Map(Object.entries(ruleSources)),nativeRule).some(i=>i.rule==='rule-owner'&&i.target==='battle-morale-check:missing'));
assert.equal(analyze(new Map(Object.entries({...ruleSources,'core/a/native/morale_kernel.hpp':'#include <vector>\nint panic(const double *p) { return int(p[MORALE_PANIC_LOSS]); }','tests/test_native_morale.gd':'extends SceneTree'})),nativeRule).filter(i=>i.rule==='rule-owner').length,0);
assert.deepEqual(manifestIssues({...owned,ruleOwners:[moraleRule]}),[]);
for (const broken of [{...moraleRule,adr:'none'},{...moraleRule,phase:'later'},{...moraleRule,symbols:[]},{...moraleRule,owners:{reference:['core/a/morale.gd']}},{...moraleRule,checks:{reference:[]}}])
  assert(manifestIssues({...owned,ruleOwners:[broken]}).length > 0, `Broken rule owner passed: ${JSON.stringify(broken)}`);
assert(manifestIssues({...owned,ruleOwners:[moraleRule,moraleRule]}).some(e=>e.includes('Duplicate/missing rule owner')));
// Part 3 (#326): the live contract runs the morale check in its native phase, with the kernel, its parameter packet and
// the comparison among the owners; the schedule (MORALE_TICK_SECONDS) is no number of the check: it stays in GDScript
// and other modules may read it (the commander of #267 did, as the time between two assessments).
{
  const live = JSON.parse(require('fs').readFileSync(require('path').join(__dirname,'../docs/architecture/modules.json'),'utf8'))
    .ruleOwners.find(r => r.rule === 'battle-morale-check');
  assert.equal(live.phase, 'native');
  for (const file of ['core/battle/api/native/morale_kernel.hpp','core/battle/simulation/native/morale_parameters.hpp','core/battle/api/morale_parameters.gd'])
    assert(live.owners.native.includes(file), file);
  assert.deepEqual(live.checks.native, ['tests/integration/test_native_morale.gd']);
  assert(!live.symbols.includes('MORALE_TICK_SECONDS'));
}
// ADR-027 (#330): damage and arrows have one rule entry each, so part 6a may turn native while the arrows stay on the
// reference; a number belongs to one rule only, and nothing another module reads is owned (the lesson of ADR-026).
{
  const damageRule = {rule:'battle-damage',adr:'ADR-027',phase:'reference',symbols:['CHARGE_KNOCKBACK','MORALE_WAVER_DAMAGE_MULTIPLIER'],
    owners:{reference:['core/a/config.gd','core/a/charge.gd'],native:['core/a/config.gd','core/a/charge.gd','core/a/native/combat_kernel.hpp']},
    checks:{reference:[],native:['tests/test_native_combat.gd']}};
  const arrowRule = {...damageRule,rule:'battle-projectiles',symbols:['ARROW_DAMAGE_MIN']};
  assert.deepEqual(manifestIssues({...owned,ruleOwners:[moraleRule,damageRule,arrowRule]}),[]);
  assert(manifestIssues({...owned,ruleOwners:[damageRule,{...arrowRule,symbols:['ARROW_DAMAGE_MIN','MORALE_WAVER_DAMAGE_MULTIPLIER']}]})
    .some(e=>e.includes('Rule symbol in two rules: MORALE_WAVER_DAMAGE_MULTIPLIER')));
  const both = {...manifest,ruleOwners:[damageRule,arrowRule]};
  const sources = {'core/a/config.gd':'const CHARGE_KNOCKBACK := 60.0\nconst CHARGE_MIN_SPEED := 40.0','core/a/charge.gd':'var push = Config.CHARGE_KNOCKBACK\nvar fast = Config.CHARGE_MIN_SPEED',
    'core/a/native/movement_kernel.hpp':'bool fast(const double *p) { return p[CHARGE_MIN_SPEED] > 0; }'};
  assert.equal(analyze(new Map(Object.entries(sources)),both).filter(i=>i.rule==='rule-owner').length,0);
  assert(analyze(new Map(Object.entries({...sources,'core/a/commander.gd':'var shock = Config.CHARGE_KNOCKBACK'})),both).some(i=>i.rule==='rule-owner'&&i.target==='battle-damage:CHARGE_KNOCKBACK'));
  // The damage kernel of part 6a may not read an arrow number while the arrows are still on their reference.
  const partSixA = {...manifest,ruleOwners:[{...damageRule,phase:'native'},arrowRule]};
  const kernel = {...sources,'core/a/native/combat_kernel.hpp':'double push(const double *p) { return p[CHARGE_KNOCKBACK]; }','tests/test_native_combat.gd':'extends SceneTree'};
  assert.equal(analyze(new Map(Object.entries(kernel)),partSixA).filter(i=>i.rule==='rule-owner').length,0);
  assert(analyze(new Map(Object.entries({...kernel,'core/a/native/combat_kernel.hpp':'double arrow(const double *p) { return p[ARROW_DAMAGE_MIN]; }'})),partSixA)
    .some(i=>i.rule==='rule-owner'&&i.target==='battle-projectiles:ARROW_DAMAGE_MIN'));
  const rules = JSON.parse(require('fs').readFileSync(require('path').join(__dirname,'../docs/architecture/modules.json'),'utf8')).ruleOwners;
  const damage = rules.find(r => r.rule === 'battle-damage'), arrows = rules.find(r => r.rule === 'battle-projectiles');
  for (const live of [damage, arrows]) {
    assert.equal(live.adr, 'ADR-027');
    // Part 6a (#337) turned the damage native with its kernel and comparison; the arrows wait for part 6b.
    assert.equal(live.phase, live === damage ? 'native' : 'reference', `${live.rule}: each part turns native with its kernel and comparison`);
    for (const file of ['core/battle/api/native/combat_kernel.hpp','core/battle/simulation/native/combat_parameters.hpp','core/battle/api/combat_parameters.gd'])
      assert(live.owners.native.includes(file), `${live.rule}: ${file}`);
    // Read elsewhere: by the movement kernel, the field assessment, the shield marker, Unit, the hero's own blow and
    // the equipment and siege modules. Owning one of them would turn main red at the first merge of such a reader.
    for (const shared of ['CHARGE_MIN_SPEED','CHARGE_EXTRA_REACH','CHARGE_FRONT_ARC','CHARGE_COOLDOWN','SHOOT_MOVE_SPEED_LIMIT','BLOCK_ARC',
      'AI_FIELD_FRONT_ARC','AI_FIELD_REAR_ARC','TERRAIN_FOREST_HIT_CHANCE','TERRAIN_BRUSH_HIT_CHANCE','TERRAIN_HIGHER_STEP','SPATIAL_CELL_SIZE',
      'HERO_MELEE_DAMAGE_MIN','HERO_BLOCK_HOLD_CHANCE','DAMAGE_TYPE_BLUNT','SIEGE_COVER_DAMAGE_MULTIPLIER','MORALE_TICK_SECONDS'])
      assert(!live.symbols.includes(shared), `${live.rule}: ${shared}`);
  }
  assert.deepEqual(damage.checks.native, ['tests/integration/test_native_combat.gd']);
  assert.deepEqual(arrows.checks.native, ['tests/integration/test_native_projectiles.gd']);
  assert(arrows.owners.reference.every(file => damage.owners.reference.includes(file)));
}
// ADR-028 (#348): the group slot table (its length, the slot of a row, the group record, the fitted centres) lives in
// the reference, the movement and combat kernels and their adapters only; a third table would drift from the packing.
{
  const slotRule = {rule:'battle-group-slots',adr:'ADR-028',phase:'native',symbols:['MAX_GROUPS','slot_of','formation_centers'],
    owners:{reference:['core/a/state.gd','core/a/movement.gd'],native:['core/a/state.gd','core/a/movement.gd','core/a/native/movement_kernel.hpp']},
    checks:{reference:[],native:['tests/test_native_movement.gd']}};
  const slotted = {...manifest,ruleOwners:[slotRule]};
  const sources = {'core/a/state.gd':'var formation_centers := PackedVector2Array()','core/a/movement.gd':'var center = battle.formation_centers[0]',
    'core/a/native/movement_kernel.hpp':'#include <vector>\nstatic constexpr int MAX_GROUPS = 9;\nint slot_of(int row) { return row * 3; }',
    'tests/test_native_movement.gd':'var center = battle.formation_centers[0]'};
  assert.equal(analyze(new Map(Object.entries(sources)),slotted).filter(i=>i.rule==='rule-owner').length,0);
  assert(analyze(new Map(Object.entries({...sources,'core/a/commander.gd':'var line = battle.formation_centers[command * 3]'})),slotted)
    .some(i=>i.rule==='rule-owner'&&i.target==='battle-group-slots:formation_centers'));
  assert(analyze(new Map(Object.entries({...sources,'core/a/native/morale_kernel.hpp':'#include <vector>\nint sums[MAX_GROUPS];'})),slotted)
    .some(i=>i.rule==='rule-owner'&&i.target==='battle-group-slots:MAX_GROUPS'));
  const {['tests/test_native_movement.gd']:_, ...unchecked} = sources;
  assert(analyze(new Map(Object.entries(unchecked)),slotted).some(i=>i.rule==='rule-owner'&&i.target==='battle-group-slots:missing'));
  assert.deepEqual(manifestIssues({...owned,ruleOwners:[moraleRule,slotRule]}),[]);
  const live = JSON.parse(require('fs').readFileSync(require('path').join(__dirname,'../docs/architecture/modules.json'),'utf8'))
    .ruleOwners.find(r => r.rule === 'battle-group-slots');
  assert.equal(live.adr, 'ADR-028');
  assert.equal(live.phase, 'native');
  for (const file of ['core/battle/model/state.gd','core/battle/rules/movement.gd','core/battle/api/native/movement_kernel.hpp',
    'core/battle/api/native/combat_kernel.hpp','adapters/godot/native/movement_adapter.cpp','adapters/godot/native/combat_adapter.cpp'])
    assert(live.owners.native.includes(file), `battle-group-slots: ${file}`);
  assert.deepEqual(live.checks.native, ['tests/integration/test_native_movement.gd']);
  // The kind of a group is read everywhere (HUD, rendering, reinforcements, the commander): never a slot symbol.
  for (const shared of ['GROUP_KINDS','ALL_GROUPS','GROUP_INFANTRY','GROUP_ARCHERS','GROUP_CAVALRY','group_kind','group_of'])
    assert(!live.symbols.includes(shared), `battle-group-slots: ${shared}`);
}
console.log('Architecture checker negative tests passed');
