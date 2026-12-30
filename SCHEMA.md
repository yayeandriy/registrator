# Script I/O schemas

Hosts run the bundles `lua/bundles.json` names (`registration`, `validation`, `layout`, `ruller`, `presence_validator`, `presence_latch`, `accumulator`, `live`, `inspect_view`, `prepare`, `kit`, `session`): each `wrap` module as `local <name> = (function() … end)()`, then the `inline` files, evaluating to a single callable. `tests/compose.lua` builds them the same way: `local fn = dofile("tests/compose.lua").load("registration"); local output = fn(input)`. The other files in `lua/` (`text`, `tables`, `routines`, `class_match`, `object_tree`, `normalisator`, `matcher`, `boxes`, `zone`, …) are modules those bundles compose; each header lists what it needs. `input`/`output` are plain Lua tables — a file's own header comment is the authoritative description of what it does; this file is a field-level index for whoever writes a host.

Field names are exactly as the scripts read them — snake_case, matching the original Rust structs these mirror 1:1 (`inventor-api`'s `crates/registrator` and `domain::ReferenceObject`).

## Shared shapes

### `ReferenceObject` (the `expected` tree both `registration.lua` and `validation.lua` take)

```json
{
  "id": "<uuid-string>",
  "yolo_classes": ["connector"],
  "ocr_values": ["SN-42"],
  "boundary": { "x": 0.0, "y": 0.0, "width": 10.0, "height": 10.0 },
  "rotation": 0.0,
  "is_anchor": true,
  "children": []
}
```

- `yolo_classes` and `ocr_values` are both optional. Also optional: `yolo_class_refs` (`{ class_id, label, vision_model_id }`, the class identity when present), `vision_model_id`, `presence`, `routines`, `wrapper`, `parts`, `member_ids`, `symmetry`, `loose_match`, `thresholds`, `real_size` (see `kit.lua` and `live.lua`).
- `boundary` is this object's own **unrotated** local footprint, in board units, positioned in its *parent's* local space (nested, not root-relative) — `rotation` (degrees) is applied around `boundary`'s own center.
- `children` is the same shape, recursively. A flat layout is just every object with `children = {}`.
- Not the same shape as the HTTP `ReferenceObjectDto` (which flattens `boundary` to top-level `x`/`y`/`width`/`height` fields) — a host adapting from that DTO needs to re-nest those four fields under `boundary` first.

### `Point`

```json
{ "x": 0.4, "y": 0.4 }
```

Quads (`Detection.corners`, `expected_corners`) are always 4 of these, ordered clockwise starting top-left: `[top_left, top_right, bottom_right, bottom_left]`.

## `registration.lua`

**Input:**

```json
{
  "detections": [
    { "t": 0.0, "detections": [ { "label": "connector", "confidence": 0.9, "x": 0.4, "y": 0.4, "width": 0.2, "height": 0.2, "corners": null } ] }
  ],
  "expected": [ /* ReferenceObject[] */ ]
}
```

- `detections` is a list of frames (usually just one). `x`/`y`/`width`/`height` are normalized `[0, 1]` camera-frame coordinates.
- `corners` is optional — omit the key entirely, or set it to JSON `null`; both mean "no real quad, axis-aligned box only".

**Output:**

```json
{
  "transform": { "tx": 0.0, "ty": 0.0, "a": 0.02, "b": 0.0, "c": 0.0, "d": 0.02, "px": 0.0, "py": 0.0 },
  "registered_detections": [
    { "label": "connector", "confidence": 0.9, "x": 0.0, "y": 0.0, "width": 10.0, "height": 10.0, "rotation": null }
  ],
  "score": 0.5,
  "matched_anchors": 1,
  "error": null
}
```

- `transform` is `null` when `error` is set (e.g. no anchor detected at all).
- One anchor quad fits the board in 4 turns × 2 windings. Every pairing whose corners land within 5% of the quad's side of the best fit counts as fitting, and the one that lands the other parts on their detections wins: a near-square anchor fits its quarter turns about as well as its true turn. An anchor read as an upright box (no `corners`) is fit the same way from its box corners, so a part turned half way round (or, square, a quarter turn) registers turned.
- The fit is then refined on the other parts it lands nearby, paired nearest first across the scene (same class before any class), keeping only those it lands about as well as the typical one (within twice the median miss): a part moved a hole over must not pull the fit off the parts left in place.

### No anchor on camera — host contract

`matched_anchors == 0` (so `transform == null`) means the board was never
placed. Hosts must **not** feed that frame to `validation.lua` and report the
result: every object would come back `missing` for want of a transform, which
reads as a failed board rather than a board nobody has found yet.

While a profile that expects an anchor has none matched, a host shows the
anchor search ("Looking for object"), holds every other row and badge back,
and — once the search runs out its completion period — ends the run with
"Object not found" instead of a list of missing parts. A profile with no
anchor to find (Presence-only) never waits.
- `registered_detections[].rotation` is only non-`null` when the *original* detection carried a real `corners` quad.
- `registered_detections[].kind` is copied through from the raw detection (`yolo` / `ocr` / `ocr:…`). Spatial extras skip unused OCR, same as Presence.

## `validation.lua`

**Input:**

```json
{
  "expected": [ /* ReferenceObject[] */ ],
  "registered_detections": [ /* same shape as registration's own output */ ],
  "thresholds": { "position": 8.0, "rotation": 30.0 }
}
```

`thresholds` is optional (and each of its two fields independently optional) — omitted fields fall back to `registration.lua`'s own `DEFAULT_THRESHOLDS` (`position = 8.0` board units, `rotation = 30.0` degrees).

**Output:**

```json
{
  "objects": [
    { "id": "<uuid>", "yolo_classes": ["connector"], "ocr_values": [], "is_anchor": true, "status": "matched", "matched_label": "connector", "matched_confidence": 0.9, "delta_position": 0.3, "delta_rotation": 2.0, "matched_x": 0.0, "matched_y": 0.0, "matched_width": 10.0, "matched_height": 10.0 }
  ],
  "extra_detections": [ /* same shape as a registered detection */ ],
  "score": 1.0,
  "matched": 1,
  "total": 1,
  "extra": 0
}
```

`status` is one of `"matched"`, `"missing"`, `"mismatched"`, `"mispositioned"`, `"misrotated"`, `"mispositioned_misrotated"`. `matched_label`/`matched_confidence`/`delta_position` are `null` only when `status == "missing"`; `delta_rotation` is additionally `null` when `status == "mismatched"`, or when neither side has an orientation to compare. A detection has an orientation only from a real quad (`corners`), never from an upright box. Its heading is its long axis unless the box is near square, and a long axis has no front: its `delta_rotation` is taken within 180° even for `symmetry = "inf"`. Claimed rows also carry `matched_x` / `matched_y` / `matched_width` / `matched_height` (board space) so later steps and overlays bind the assigned box, not the expected slot.

An unclaimed non-OCR detection is an extra. When parts of its class were claimed, it is one only with at least 0.85 of the weakest claimed one's confidence: a reader takes a bare hole or a shadow for a part less surely than the parts on the board. The same holds for `layout.lua`.

A box claimed off its slot (`mispositioned`, `mispositioned_misrotated`) that reads below 0.85 of the weakest part of its class sitting on its slot is let go by the same rule: the slot scores as unclaimed (`missing`, or `mismatched` on a near box), and the box is not an extra either.

## `layout.lua`

Global min-cost assignment of detections to expected objects. Independent of `validation.lua`'s greedy flatten-order claim. Same output shape as `validation.lua`. When `enabled` is `false`, returns `validation` unchanged so the host can leave the step in the chain.

**Input:**

```json
{
  "expected": [ /* ReferenceObject[] */ ],
  "registered_detections": [ /* same as validation */ ],
  "validation": { /* output of validation.lua */ },
  "thresholds": { "position": 8.0, "rotation": 30.0 },
  "enabled": true
}
```

`enabled` omitted → on. Cost is center distance when the detection is one of the object's classes by `class_match` (class_id, then model + label, then label — the same identity `validation.lua` claims with), or for a text-only object a read holding one of its texts; otherwise unused. Then the same mismatched / missing pass as `validation.lua`.

**Output:** same shape as `validation.lua` (including `matched_*` on claimed rows). As there, placements of one class on one box are one physical part and count once.

Spatial pipeline: `validation.lua` → `layout.lua` → `ruller.lua`.

## `ruller.lua`

Applies per-object Spatial pose thresholds after `validation.lua` / `layout.lua`. Matching / extras / mismatched-vs-missing are unchanged. Position compares the previous step's `delta_position` (inspect `N away`) to the catalog number — no second measurement.

**Input:**

```json
{
  "expected": [ /* ReferenceObject[] — optional thresholds: { distance, rotation } */ ],
  "registered_detections": [ /* same as validation */ ],
  "validation": { /* output of validation.lua */ },
  "thresholds": { "position": 8.0, "rotation": 30.0 }
}
```

`expected[].thresholds.distance` is millimetres when the object has `real_size` (`{ long, lat }`, mm): `delta_position` is turned into mm by `real_size.long` over the placement's longer side, and written back. Without `real_size` it is board units (same as inspect `N away`). When unset, ruller uses global `thresholds.position` vs `delta_position`, in board units.

`rotation` is degrees and is independent: per-object when set, otherwise global `thresholds.rotation`. Applied only when `expected[].symmetry` is `60` / `90` / `120` / `180`. `inf` and `0` leave the `validation.lua` rotation classification unchanged.

**Output:** same shape as `validation.lua`.

## `presence_validator.lua`

Content / presence check — **no spatial registration**. Used by the Constructor Validation pipeline step (and any host that only cares whether expected content showed up).

**Input:**

```json
{
  "expected": [ /* ReferenceObject[] — may include presence, ocr_values, yolo_classes */ ],
  "detections": [
    { "label": "connector", "confidence": 0.9, "x": 0.1, "y": 0.1, "width": 0.2, "height": 0.2, "kind": "yolo" },
    { "label": "59364-7206143-1-4363", "confidence": 1.0, "x": 0.1, "y": 0.4, "width": 0.6, "height": 0.1, "kind": "ocr" }
  ],
  "catalog": [
    { "id": "<uuid>", "name": "Test D07", "yolo_classes": ["test_1_lower", "test_1_upper"], "ocr_values": ["D07"] }
  ],
  "opts": { "anchor_extras": true }
}
```

- Participates when `presence: true` **or** non-empty `ocr_values` (same membership as Constructor Presence rail).
- Location-free: each class needs a box and each text a read anywhere in the frame; how a part's detections sit against each other matters only through a wrapper (`wrapper.lua`). Each box and read counts for one part; parts lacking the fewest detections claim first.
- `kind`: `"ocr"` / `ocr:*` → OCR string; anything else (including omitted) → YOLO class label.
- `catalog` / `opts` are both optional and off by default (zero behavior change for any caller that omits them) — see "Catalog-anchored extras" below.

**Matching** (modalities independent — no cross-fallback). One ReferenceObject with YOLO + N texts yields **1 + N** result rows:

| Check | When | Rule |
|-------|------|------|
| OCR | non-empty `ocr_values` | One required row per expected string (AND). Loose text match, anywhere in the frame. |
| YOLO | `presence: true`, non-empty `yolo_classes`, and a `vision_model_id` | One box per listed class, anywhere in the frame. Objects that share a class take boxes in order of how few of their detections are missing, so the one whose text is read wins. |

**Extras** (modality-scoped):
- Unclaimed YOLO boxes when at least one YOLO check ran
- OCR strings that satisfied none of the expected `ocr_values` when at least one OCR check ran

**Absent parts** (`presence_absence.lua`): an object whose `routines` hold `absence_validate` (a Presence count of 0) must not show. It is judged after every other part has claimed its detections, on what is left: with no box of any of its classes (with a `vision_model_id`) and no read of any of its texts it is one `matched` row (`presence: false`); otherwise it has no row, its boxes stay unclaimed and list as extras, and each read of its texts is an extra with `kind: "ocr"` and `absent: true` (kept by every live strip), so the view fails.

**Catalog-anchored extras — toggleable module (`opts.anchor_extras`):**

Off by default. When a host passes `catalog` (every project component, not
just the active profile — same `yolo_classes`/`yolo_class_refs`/`ocr_values`
shape as an expected object, plus `name`) and sets `opts.anchor_extras = true`,
unclaimed YOLO boxes are clustered into full-class-set instances per
catalog signature by proximity, i.e. "anchor a class by the other
detections around it in the same frame" — and named from the catalog via interior OCR:

- A component's classes are its `yolo_class_refs` when it has them (class
  and model, so another model's class of the same name is no instance of
  it), else its `yolo_classes` labels.
- A signature owned by exactly **one** catalog component is unambiguous —
  named without needing OCR at all.
- A signature shared by several components (e.g. two stamps that only
  differ by a printed code) requires OCR to disambiguate, using the same
  unique-vs-shared-needle rule (unique needles outweigh shared ones). No OCR yet →
  the instance is still emitted (never silently dropped) with
  `matched_label: null`; `presence_latch.lua` keeps the sticky name once
  OCR confirms it, even if a later tick's OCR briefly misses again.
- Boxes whose class does not belong to any catalog signature at all still
  come back as plain unclaimed rows (unchanged from the always-on shape).
- This path ignores whether any profile check ran (`expect_yolo`) — an
  unexpected component may not share any class with the active profile.

`extra_detections` rows produced this way carry `kind: "extra"` and an
extra `matched_label` field (the catalog component name, or `null` when
ambiguous) alongside the usual `label`/`x`/`y`/`width`/`height`.

**Output:**

```json
{
  "objects": [
    {
      "id": "<uuid>",
      "yolo_classes": ["connector"],
      "ocr_values": [],
      "is_anchor": true,
      "presence": true,
      "status": "matched",
      "matched_label": "connector",
      "matched_confidence": 0.9,
      "match_kind": "yolo"
    }
  ],
  "extra_detections": [ /* unused YOLO and/or unused OCR for checked modalities */ ],
  "score": 1.0,
  "matched": 1,
  "total": 1,
  "extra": 0
}
```

`status` is `"matched"` or `"missing"`. `match_kind` is `"yolo"` or `"ocr"`.

## `presence_latch.lua`

Sticky session merge after `presence_validator.lua`:
- **once matched, stay matched**
- **once a YOLO extra is seen, stay listed** (so a 1–2 frame dropout cannot clear EXTRA and spuriously PASS)
- **once a catalog-anchored extra (`kind: "extra"`) is named, keep that
  name for the same physical box (IoU)** even on a tick whose OCR read
  fails and comes back ambiguous (`matched_label: null`)

**Input:**

```json
{
  "result": { /* PresenceValidationResult from presence_validator.lua */ },
  "latched": [
    { "key": "<uuid>|yolo", "object": { /* PresenceObjectValidation with status matched */ } }
  ],
  "latched_extras": [ { /* PresenceDetection (YOLO only) */ } ]
}
```

- `latched` / `latched_extras` are optional / may be `[]` on the first tick.
- `key` is optional on each entry (derived as `id|match_kind` for YOLO,
  `id|ocr|<needle>` for OCR when omitted).
- OCR-kind extras (a forbidden text that was read) are listed for the tick that reads them and never sticky.

**Output:**

```json
{
  "result": { /* sticky rows + sticky YOLO extras; matched/total/score/extra recomputed */ },
  "latched": [ { "key": "<uuid>|yolo", "object": { /* … */ } } ],
  "latched_extras": [ { /* PresenceDetection */ } ]
}
```

Host stores `latched` + `latched_extras` between ticks and feeds them back. Spatial validation uses a host-side extras latch (no Lua script).

## `accumulator.lua`


**Input:**

```json
{
  "frames": [ { "detections": [ { "label": "connector", "confidence": 0.9, "x": 0.4, "y": 0.4, "width": 0.2, "height": 0.2, "rotation": null, "corners": null } ] } ],
  "thresholds": { "iou": 0.2, "min_presence_ratio": 0.25 }
}
```

- A `detections` entry is the union of raw (`corners`) and registered (`rotation`) shapes — both optional; either or neither may be present.
- Coordinate-space agnostic — the same script and defaults work unchanged on raw normalized `[0,1]` frame coordinates or board-unit registered ones.
- `thresholds` is optional, same partial-override behavior as `validation.lua`'s own.

**Output:**

```json
{
  "detections": [
    { "label": "connector", "confidence": 0.9, "x": 0.405, "y": 0.405, "width": 0.2, "height": 0.2, "rotation": null, "corners": null, "presence": 6, "presence_ratio": 0.75 }
  ],
  "accepted": 1,
  "dropped": 1,
  "total_frames": 8
}
```

`rotation`/`corners` are only present on an output detection when at least one of its cluster's own frame-appearances carried one. A detection's `class_id` and `vision_model_id` carry through; boxes of one label but different `class_id` (a `wrapper:` tagged copy) never share a cluster.

## `normalisator.lua`

Frame-only OCR rewrite (no expected needles). **Always English:** output is ASCII `A–Z` / `0–9` only (Cyrillic/Greek/fullwidth folded). Hosts run this when the profile has any component text values, on every OCR detection.

**Input** (first matching shape): `{ "value": "a b c" }` / `{ "values": ["a b c"] }` / `{ "detections": [ { "label", "kind", ... } ] }` / `{ "frames": [ { "t", "detections" } ] }`

**Output** mirrors the input. `kind` starting `ocr` has `label` uppercased with whitespace and punctuation removed (`A B C` → `ABC`, `P-06` → `P06`). YOLO labels are unchanged.

## `matcher.lua`

Presence / Spatial text match — not registration. Expected text is matched when it appears inside any found string (or the LTR concatenation of `found`) after `normalisator.lua`.

**Input:** `{ "hay": "…", "needle": "…" }` or `{ "found": ["A","B","C"], "expected": "Abc" }` or `{ "detections": [Detection], "needles": ["X04", "P06"] }`

**Output:** `{ "matched": true, "index": 1, "from": 1, "to": 1 }` or a `from`/`to` span for concat hits. With `detections`: `{ "detections": [Detection] }` where each OCR read holding a needle anywhere but as its whole text becomes one read per needle place (`label` the needle, `read` the text read, box sliced across by the needle's place). `live.lua` and `presence_validator.lua` split reads this way before scoring, so a read OCR joined over several parts ("X04 P06") counts for each.

Lookalikes O/0, I/1, S/5, B/8 match each other. A code also matches read upside down ("P06" as "90d") when each of its characters has a turned form (0 1 5 8 H N X Z, 6↔9, M↔W, P↔D); a split piece of an upside-down read is cut from the box's right edge.

## `zone.lua`

Board-space zone membership, a module of the `live` and `session` bundles (`zone.point_in_zone`, `zone.filter_keep`, `zone.zone_member_ids`, …). Hosts reach it through the `zone.hits` session op.

`hits { objects, zones }` — per placement (nested ones in board space), every usable zone whose polygon holds its whole box; a box in several zones lists each. Placements in no zone are left out. This is the `zone_hits` input of `report.build`.

Frame slack is `0.02`. Exclusive assignment: each placement belongs to the smallest containing zone; a tip always belongs to its own zone.

`zone.zones_on(zones, tree)` keeps the usable zones whose tip is one of the tree's placements. `zone.inside_regions(regions, detections)` keeps the detections whose centre lies in one of the frame polygons.

## `live.lua`

One inspect tick (Inventor Space through `registrator::run_live_inspect`; iOS `RegistratorRunner.process`). Host composes the `live` bundle of `lua/bundles.json`: its libraries as locals, then `live_strip.lua` / `live_spatial.lua` / `live_window.lua` / `live_zoned_dets.lua` / `live_zoned.lua` / `live.lua` sharing one chunk. `register_with` calls `registration.lua` with `{ "op": "register_with", "transform", "detections" }` — not a second inverse map.

**Input (inspect):**

```json
{
  "expected": [ /* ReferenceObject[] */ ],
  "frames": [ { "t": 0.0, "detections": [ /* Detection */ ] } ],
  "presence": true,
  "spatial": true,
  "layout": true,
  "frame_aspect": 1.0,
  "accumulator_thresholds": { "iou": 0.2, "min_presence_ratio": 0.25 },
  "validation_thresholds": { "position": 8.0, "rotation": 30.0 },
  "presence_overlay": [ /* PresenceDetection */ ],
  "catalog": [ { "id": "<uuid>", "name": "Screw", "yolo_classes": ["screw"],
                 "yolo_class_refs": [ { "class_id": "<uuid>", "label": "screw", "vision_model_id": "<uuid>" } ] } ],
  "zones": [ { "object_id": "<uuid>", "points": [ { "x": 0, "y": 0 } ] } ],
  "completed_zone_ids": []
}
```

A detection in `frames` or `presence_overlay` that carries `corners` (a mask quad) is scored by the quad's image bounds (`boxes.quad_bounds`), not by its own box; overlay detections are reported back without `corners`.

**Output:** `{ "presence", "spatial", "transform", "zone_transforms": [["<id>", { "tx", "ty", "a", "b", "c", "d", "px", "py" }]], "visible_zones": [{ "object_id", "member_ids" }], "zone_regions": [{ "object_id", "region": [{ "x", "y" }] }], "anchor": "not_required"|"searching"|"found", "lacks" }`. `searching` carries no rows.

Zones count only when `spatial` is on and their tip is an expected placement; one is enough to score zone by zone. Each zone's tip places its polygon in the frame; Spatial scores only the detections inside it, and only while the whole polygon is in the frame. A wrapped tip (a group's wrapper, below) binds only the box tagged for it, and a plain tip only an untagged box, so tips of one class are told apart by their parts. `zone_regions` lists every zone whose polygon lies whole in the last frame (also one scored for good, in `completed_zone_ids`), the polygon in frame coordinates. With zones, Presence counts only the detections inside the polygon of a visible zone.

**Wrapper** (`wrapper.lua`, before Presence and Spatial): an expected object with `wrapper` (`{ "class_id", "label", "vision_model_id" }` or `{ "text" }`) and another detection besides, or `parts` (the same shapes), is reduced to that wrapper. `parts` make it a group's wrapper: its box must also hold a detection of each part, in a box of its own, and those boxes are not consumed (the parts are placements scored on their own); a box that misses only parts stays for others of its class. `member_ids` names those part placements on the same view: a matched wrapper turns `missing` while a member this tick scored does not match. A complex tip anchors only on a box holding each of its parts, so with a part unseen the view keeps `searching`. In every frame and in `presence_overlay`, a wrapper box counts only when each of the object's other classes and texts has a box with ≥ 60% of its area inside it; the YOLO boxes it holds are consumed, and a wrapper box missing one is dropped. Frame-local boxes only, so it holds with or without an anchor. The output carries `lacks` (also while the anchor is searched for): `{ "<object id>": [{ "label", "kind": "class"|"text", "why": "unseen"|"outside" }] }` for each wrapped object whose wrapper is unseen, or whose best wrapper box (fewest misses) fails to hold a detection, from the Presence overlay or the last frame. `outside` is seen, but in no wrapper box.

## `inspect_view.lua`

Settle which ProfileView to score.

**Input:** `{ "op": "settle"|"scope"|"collect_anchors", "objects", "detections": [{ "label", "confidence", "class_id", "vision_model_id" }], "latched", "completed", "picture"? }`

**Output:** `{ "view_id" }` / `{ "objects", "view_id", "awaiting_view", "picture_view_id"? }` / `{ "objects" }`. `picture` (`scope`) is the latest detections alone: `picture_view_id` is the latched view while any of its tips is on them, else the view they settle.

Views are told apart by their tips: each view's anchors (`is_anchor`), or every placement of a view with no anchor whose placements are all Presence (`routines` holds `presence_validate` and not `spatial_validate`). A placement holding `absence_validate` is never a tip and does not stop the view's others being tips. `settle` and `collect_anchors` read only tips, so objects must carry `routines`.

**`filter_detections`** — which detections the scoped view keeps, one call per batch.

**Input:** `{ "op": "filter_detections", "objects"?, "view_class_ids"?, "view_models"?, "catalog": [{ "class_id"?, "label", "vision_model_id"? } | "<class label>"], "detections": [{ "kind", "label", "class_id"?, "vision_model_id"? }] }`. Without `view_class_ids` / `view_models` the refs come from `objects`.

**Output:** `{ "keep": [bool] }`, one flag per detection in order. Kept: everything when the view has no class or model refs; OCR; a stamped class on the view; an unstamped box from a view model; a box of a `catalog` class, so an unplaced profile component can fail as an extra. A catalog class is matched by `class_match.similar`: its class id, else its model and label, so another model's class of the same name stays out; a bare label matches any model's box with that label (case and space-vs-`_` aside).

## `prepare.lua`

The Spatial objects (all of them when none is Spatial), one marked `is_anchor`: the marked one, else the largest. A dropped node's Spatial descendants move up, keeping their place on the board.

**Input:** `{ "objects": [ /* ReferenceObject[] */ ] }`

**Output:** `{ "objects": [ /* ReferenceObject[] */ ] }`.

## `kit.lua`

A profile's placements, the project's components and the class catalog, turned into live scoring inputs. Hosts call it whenever the profile, its components or a threshold draft change, not per detection.

**Input:** `{ "objects": [placement], "components": [component], "classes": [class], "profile_id": "uuid", "draft": { "component_id", "thresholds": { "distance"?, "rotation"? } }? }`. A placement is the API's `ReferenceObjectDto` (`id`, `profile_view_id`, `name`, `component_ids`, `routines`, `x`, `y`, `width`, `height`, `rotation`, `is_anchor`, `loose_match`, `children`); a component is `ComponentDto` (`id`, `inspection_profile_id`, `name`, `class_ids`, `text_values`, `symmetry`, `thresholds`, `real_size` (`{ long, lat }`, mm), `wrapper_class_id`, `wrapper_text`, `part_ids`, `wrapper_part_id`); a class is `ClassDto` (`id`, `label`, `vision_model_id`). Nulls read as empty.

**Output:**
- `expected`: one object per placement, children nested, with the placement geometry plus `yolo_classes` (labels of the linked classes, once each; a part with no class and no text uses the class whose label matches its name, else the name; a text-only part gets none), `yolo_class_refs` (`class_id`, `label`, `vision_model_id`), `ocr_values` (trimmed text, without blanks and unfilled formulas starting `=` or holding `{`), `vision_model_id` (first linked class with one), `symmetry` (first linked component's, else `"inf"`), `thresholds` (the draft for its component, else the first linked component's; omitted when unset), `real_size` (the first linked component's when both sides are above 0; else omitted), `wrapper` (the first linked component's wrapper class `{ class_id, label, vision_model_id }` or text `{ text }`, only while it is one of the part's detections and the part has at least two, counting parts; a group's wrapper part is held by its wrapper class, else its first class; else omitted), `parts` (when the first linked component is a group's wrapper, the catalog component whose `wrapper_part_id` it is and whose `part_ids` hold it: the classes `{ class_id, label, vision_model_id }` and texts `{ text }` of the group's other parts, read as `ocr_values` are; empty without a linked class); `member_ids` are the other placements of that group on the same view).
- `catalog`: components of this profile or of none, that have a class label or a text: `id`, `name`, `yolo_classes`, `yolo_class_refs` (`{ class_id, label, vision_model_id }` per class), `ocr_values` (every non-blank text).
- `needles`: every `expected` OCR value once, in tree order.
- `presence`: some placement asks for `presence_validate` or `absence_validate` (a part the view must not hold, judged by Presence). `spatial`: some placement asks for `spatial_validate`, or the profile has placements and asks for neither.

## Session ops — `session_host.lua`

Every live-session decision a client used to make: the verdict it shows, OCR settle, zone latch, the settle gate, completion, the next still, the anchor search and router completion. Hosts compose the `session` bundle of `lua/bundles.json` (its `wrap` modules as locals in that order, then `session_host.lua`) (Rust: `registrator::run_session_op`; Inventor Space: `inventor_live::session_op` / `LiveSession`; iOS: `SessionOps`). Clients keep the counters each op hands back and paint the answer; they decide nothing.

**Input (JSON text):** `{ "module": "verdict"|"session"|"zones"|"zone"|"ocr"|"extras"|"view"|"report"|"populate"|"detect", "op": "<name>", "args": { ... }, "keep"?: ["<arg>", …] }`. `null` reads as absent. The args named in `keep` are not sent: the op gets what it returned under those names last time in this VM, and they stay in it instead of being returned; a failed op keeps what was kept before. A host that calls one VM for a whole run (Rust: `registrator::SessionVm`) keeps the run ops' `state` and `window` this way.

**Output (JSON text):** the op's result table. Empty tables encode as `[]`.

`Verdict` = `{ result: "pass"|"fail"|"pending"|"scoring", matched, total, incorrect, missing, extra, complete, no_expectations, rows: [{ object_id?, label, status, confidence?, matched_label?, delta_position?, delta_rotation?, match_kind?, zone? }] }`. A part's row of a zoned run, and a Spatial `extra` row, wear `zone`: the object id of the tip whose zone they landed in. `complete` is counts only; `pass` also needs `incorrect == 0`.

| op | args | result |
|----|------|--------|
| `verdict.from_presence` | `presence` (Presence result), `lacks?` (live) | `{ verdict }` — a failed row of an object in `lacks` carries them; each of `extra_detections` is an `extra` row named by its `label` |
| `verdict.from_spatial` | `spatial` (Validation result), `hold`, `lacks?` | `{ verdict, objects, hold }` — a matched row survives one soft fail |
| `verdict.merge` | `presence?`, `spatial?`, `ocr_labels`, `needles`, `ocr` (`ocr.progress` args minus rows/needles) | `{ verdict, ocr }` — one row per object (also Presence-only: a part's class and text checks fold into one) by status rank, a part row winning a tie over its text row; Spatial's OCR extras out (a Presence one is a forbidden read and stays, failing the run), unsettled text misses `pending`. A failed row carries `lacks`: those its checks brought, else each missed check of a part whose checks name different detections (`why: "unseen"`) |
| `verdict.lines` | `rows`, `objects: [{ id, routines, group?, wrapper? }]` | `{ lines: [{ outcome: "pass"|"pending"|"fail", routine: "presence"|"spatial"|"both"|"absence"|"extra", group?, group_outcome? }] }` aligned with `rows`; `group` is the object’s, else that of the wrapper whose zone the row landed in, `group_outcome` the worst of that group’s rows — matched passes, pending (or no status) waits, any other status fails; an extra row is `extra`, another row its object's routines (`absence` for `absence_validate`, `both` for Presence and Spatial), `presence` when it runs neither or is unknown (`verdict_lines.lua`) |
| `ocr.progress` | `wants_ocr`, `engine_off`, `backend_ran`, `rows`, `needles`, `read_labels`, `box_ticks`, `empty_ticks` | `{ ready, tick_finished, has_match, reads_expected, read_hits, box_ticks, empty_ticks }` |
| `ocr.drop_stale` | `frames`, `live_labels`, `needles`, `ocr_ticked` | `{ frames }` |
| `ocr.text_reads` | `mode` (`frame` · `window` · `view`), `reads`, `frames`, `pool`, `needles` | `{ reads, pool }` — the reads Presence scores: `window` adds expected text read in the window's frames, `view` adds expected text kept in `pool` since the view began. The host keeps `pool` and empties it when the view changes |
| `zones.latch` | `holds`, `visible`, `verdict`, `seen?` (handed back), `agree?` (1), `zone_ids?` | `{ holds: [{ object_id, pass, rows }], seen }` — a visible zone locks once its settled parts said the same `agree` times |
| `zones.compose` | `zone_ids`, `live`, `holds`, `visible` | `{ verdict, zones: [{ object_id, matched, total, pending }] }`; each member row wears `zone`, the object id of the tip whose zone it landed in |
| `zone.hits` | `objects: [{ id, boundary: { x, y, width, height }, rotation?, children? }]`, `zones: [{ object_id, points: [{ x, y }] }]` | `{ hits: [{ id, zones: [object_id] }] }`: each placement and the zones whose polygon holds its whole box; placements in none are left out |
| `zones.latch_rows` | `verdict?`, `latched` | `{ verdict?, latched: [Row] }`: a part matched on the still keeps its matched row; surplus is never latched; the host drops `latched` when the still changes |
| `session.settle` | `verdict`, `published`, `candidate`, `hits`, `dirty`, `readings` | `{ publish, candidate, hits, fingerprint }` |
| `session.readings_ready` | `ocr_done`, `want_spatial`, `spatial_scored`, `want_presence`, `presence_scored` | `{ ready }` — every engine asked for has finished its tick |
| `session.completion` | `verdict`, `zoned`, `zone_holds`, `zone_count`, `multi_view`, `view_done`, `views_left`, `done_results`, `ticks_on_view`, `fail_ticks`, `extra_ticks`, `window_frames`, `fail_frames`, `tick_ms`, `await?`, `finish?` | `{ action: "none"|"view"|"finish", result?, view_result?, fail_ticks, extra_ticks? }` — `await` (the still's view is in await mode) never ends the still; `finish` (the operator pressed Finish) ends it now with the `stop` result; on a multi-view still nothing fails it, surplus included, until it has settled (`ticks_on_view`), and surplus must then stay as long again (`extra_ticks`, handed back) — the next part on its way in is surplus, and no miss ends the still while it shows; a single view fails on surplus at once |
| `session.next_view` | `proposals`, `proposal`, `window_frames`, `tick_ms` | `{ proposals, adopt? }` |
| `session.anchor_search` | `ticks`, `fail_frames`, `tick_ms` | `{ ticks, missing }` |
| `session.router_completion` | `ready`, `any_value`, `defaultable`, `seen`, `started`, `fail_ticks`, `fail_frames`, `tick_ms` | `{ result?, use_defaults?, fail_ticks, started }` — the grace starts with the first read of anything (`seen`); `started` is handed back. When all that is still unread has a default (`defaultable`), the scan passes with `use_defaults` instead of failing |
| `session.switch_wait` (`session_switch.lua`) | `delay` (s), `t` (s), `running`, `reads` (this tick: `kind`, `label`, `class_id?`, `vision_model_id?`), `expected` (expected objects), `needles`, `state?` (handed back) | `{ state, stop, due, clear, progress }` — only reads of an expected class or text count; once a running run has seen one, `delay` with none sets `clear` and `stop` (the run ends, its verdicts kept); a finished run clears the same way; once clear, `due` on the first read that counts, never on the timer; `progress` (0–1) is how much of `delay` has passed clear; `delay` 0 never stops or starts |
| `session.ticks_for_frames` | `frames`, `tick_ms` | `{ ticks }` — phone frames (12 fps) as ticks, never under two |
| `session.stop` | `verdict?` | `{ result }` — a manual stop passes only on a complete pass |
| `session.run_stop` | `verdict?` (the one shown), `on_view?`, `views: [view_id]`, `done: [{ view_id, result }]` | `{ result }` — the operator stops the run: over several views it passes only when every one was seen and passed (kept, or on camera with a complete pass); else as `session.stop` |
| `session.standing` | `result?`, `verdict?`, `on_view?`, `views`, `done` | `{ result? }` — what a run kept now is kept with: its `result` once over; else `fail` when a view failed, `pass` when every view passed (one view: the shown verdict once final), absent while open |
| `session.rescan` | `views_done: [{ view_id, result }]`, `phase`, `view_id?`, `verdict?`, `result?` | `{ failed, forget?, result? }` — failed when the run ended failed, a view finished failed, or the view on camera (`phase` `scored`) reads failed; then `forget` is the failed views in order, then that view once, and `result` clears; otherwise `result` stays |
| `session.reads` | `state?`, `window?`, `run`, `rules`, `reads: [Det]`, `text_read`, `t` (s since the run began) | `{ state, window, done, score? }` — one tick's reads into the frame window (latest `rules.window` frames, stale text dropped, `text_reads` by `rules.text_reads`); `score = { frames, presence_detections, latched_view_id?, completed_view_ids, completed_zone_ids, spatial_hold? }` is the scorer's input; `done` once the run is over. `window` is handed back to this op only and starts over when a view restarts |
| `session.tick` | `state`, `run`, `rules`, `scored = { presence, spatial, presence_verdict?, spatial_verdict?, spatial_hold?, view_id?, picture_view_id?, awaiting_view, awaiting_anchor, visible_zones }` | `{ state, snapshot }` (`snapshot.standing` = `session.standing`; `snapshot.marks: [{ label, tone: "found"|"incorrect"|"wrong"|"unscored", row? }]` aligned with the last `reads`: the row each read is painted for — `matched_label` (else label) by `class_match.key`, a text row also a read holding its text; text rows take text reads only, class rows boxes only; missing and pending rows none; each mark also has `unit?`, `unit_tone?` and `anchor?` from `verdict_units.lua` — `unit` is the component box the read is part of (its object’s id, or its complex’s `group`): the read each of the unit’s rows is paired with, unpaired reads of a complex’s inner parts inside it, and the nearest unpaired read of each other class and text the object expects, never a surplus; `unit_tone` is `incorrect` while a row of the unit fails, `unscored` while one waits, else `found`; `anchor` marks a read of an anchor that has not failed, paired or of a class or text only anchors expect) — every step on the scorer's answer in order: next-view vote, replaced view (the picture shows another view twice running, or the window scores it: a settled view ends on what it showed before any surplus (passing when complete but for it), never an await or zoned still; until then a picture of another view is not judged), view change, awaiting view, anchor search, merge, zones, latch, settle, completion |
| `session.finish` | `state`, `run`, `rules` | `{ state, snapshot }` — the operator's Finish ends a settled await still as an automatic completion would |
| `session.stop_run` | `state`, `run` | `{ state, snapshot }` — the operator's Stop: `session.run_stop` on the run as it stands; a zoned run is judged on its zones, not its views |
| `session.rescan_run` | `state`, `run` | `{ state, snapshot, forget? }` — `session.rescan`, then failed views and a failed end are dropped and the next view is awaited |
| `session.reopen_run` | `state`, `run` | `{ state, snapshot }` — a finished run of several views (`reopenable`) opens again: every view keeps its result, the next view is awaited with none closed, and the first one adopted drops its result and is scanned over |
| `extras.sticky` | `latched: [{ detection, misses }]`, `current` (registered extras), `seen?` (every detection of that label this tick) | `{ latched, detections }` — same-class IoU ≥ 0.2 clusters to the most confident box; a prior follows its IoU match, survives 3 misses only while its class is absent from `seen` (defaults to `current`), and drops once its class has current extras |
| `view.settle` | `objects`, `detections`, `latched?`, `completed` | `{ settled, view_id? }` — `inspect_view` settle over placement views |
| `view.scope` | `objects`, `view_id?`, `completed` | `{ ids, anchors_only }` — the settled view's roots; one view keeps all; else the open views' tips |
| `view.frame` | `objects`, `view_id?`, `completed`, `catalog_keys`, `detections: [{ kind, label, vision_model_id? }]` | `{ class_ids, keep }` — per detection: class id by (label, model) on the view, labels by `class_match.key` (case and space-vs-`_` aside; `""` none) and `inspect_view` `filter_detections` against the view's tree, the open tips while waiting, or all with one view |
| `report.build` | `anchor_searching`, `expected`, `profile_objects?`, `anchor_count`, `presence?`, `spatial?`, `validation_objects` (or `verdict_rows`: the settled verdict's rows, mapped one per placement with unsettled rows as `missing`), `names: [{ id, name }]`, `ocr_labels`, `ocr_detections`, `catalog: [{ id, display_name, yolo_classes, ocr_values }]`, `zones: [{ object_id, hex? }]`, `zone_hits: [{ id, zones }]` | `{ entries, sections, awaiting_anchor, no_expectations, no_anchor }` |
| `report.placeholder` | `expected`, `presence`, `spatial` | `{ kind: "presence"|"spatial"|"none", presence?, spatial? }` — all-missing rows before the first live result |
| `report.no_anchor` | `objects`, `anchor_count` | `{ no_anchor }` — Spatial is on but nothing can anchor |
| `report.summary` | `results: ["pass"|"fail"|"pending"|"scoring"]` | `{ result, passed, failed }` — a report's inspections together: fail once any failed, pass when there is one and all passed, else pending (`report_runs.lua`) |
| `populate.place` | `detections: [{ label, confidence, x, y, width, height, rotation?, kind: "yolo"|"ocr", class_id? }]` (board units), `components: [{ id, name, class_ids, text_values }]`, `classes: [{ id, label, geometry? }]`, `placed?: [{ component_id, x, y, width, height }]` (the view's boxes), `counted?: [component_id]` (Presence on the view), `only?: [component_id]`, `picked?: [class_id]`, `none_picked?: bool`, `reads?: "yolo"|"ocr"|"all"`, `kind?: "spatial"|"presence"`, `areas?: [[{ x, y }]]` (board-unit polygons), `iou?` (0.5), `separate?: bool` | `{ placements: [{ component_id? , new?, x, y, width, height, rotation }], counts: [{ component_id?, new?, count }], new_components: [{ name, class_ids, text_values, width, height, geometry? }], skipped, duplicates, outside, unpicked, conflicts, out_of_area }` — with `areas`, a box (class or text) whose middle lies in none of them is dropped first and counted in `out_of_area`; class boxes collapse class-agnostically (NMS); a class box takes the text whose middle it holds; a box is the component with its text, else (no text) the one linked to its class, else the one named like it (for a class box, never one that only reads texts), else a new one made once per text or class, with its class's `geometry` when it has a class; a class box's class is the one its `class_id` names (none when no class has it), else the one labelled like it; `new` is a 1-based index into `new_components`; a catalog component's box overlapping one of its `placed` boxes by `iou` is dropped and counted in `duplicates`; with `only`, a box goes to the first of those whose texts hold its text, else the first linked to its class, nothing new is made, names do not count, and the rest count in `outside`; `reads: "yolo"` drops text boxes, `"ocr"` class boxes; with `picked`, a class box whose label is none of those classes is dropped first and counted in `unpicked` (text boxes are read as before); a `picked` holding none of `classes` picks every class, or none with `none_picked`; `kind: "presence"` places nothing and counts each component's boxes in `counts`; Spatial skips `counted` components and Presence components with `placed` boxes, each in `conflicts`; with `separate`, a box goes to the first component it is that is free (Spatial: holds no `placed` box; either: took no box earlier in the call), else to a new one of its own named after it and numbered past the names taken (`square`, `square 2`), Presence counting each so 1; a Spatial box overlapping a `placed` box of any of them is a duplicate, and with none free a box goes to the first under `only` and is a conflict when the first is held the other way |
| `test.got` | `result`, `profile_id`, `views_done: [{ view_id, verdict?: { rows } }]`, `view_id?`, `verdict?: { rows }` | `{ result, profile_id, rows: [{ object_id?, zone?, label, status }] }` — what a test run got: the rows of every view it went through (finished ones, then the live one when not among them) that are neither matched nor pending; only an extra keeps its zone |
| `test.judge` | `expected`, `member?`, `got` (each `{ result, profile_id?, rows }`), `known?: [object_id]` | `{ holds, differences: [{ kind: "profile", expected, got? } | { kind: "row", label, got, expected }] }` — `member` is the suite's test of the picked profile (router tests): it gives result and rows, `expected.profile_id` wins when set; rows of objects not in `known` expect nothing; a fail expecting no row takes any rows; zone-named rows match first; every moved status equals any other; `holds` = same result and no difference |
| `frames.limits` | — | `{ window, miss_hold, view_dwell, next_view, anchor_timeout }`, each `{ min, max }`: what a count accepts (`frame_rules.lua`) |
| `frames.resolve` | `platform: { window?, miss_hold?, miss_seconds? }`, `chosen: { <count>? }` | `{ platform, used }`, both a full set of the five counts: unsaved window and miss hold are 12, `miss_seconds` (×12, rounded) stands for an unsaved `miss_hold`, `view_dwell`/`next_view` follow the used window, `anchor_timeout` the used miss hold, `chosen` wins, everything held to `frames.limits` |
| `compare.detections` | `frames: [{ ios: [Box], desktop: [Box] }]`, Box `{ label, confidence, x, y, width, height }` | `{ frames: [{ matched, mean_iou }], ios_detections, desktop_detections, matched_pairs, match_rate, mean_matched_iou }` — per frame the most confident device box takes the unused desktop box of its label it overlaps most (IoU ≥ 0.5); `match_rate` over the larger side (`log_compare.lua`) |
| `view.preview_hold` | `phase`, `restarted` | `{ hold }` — a relayed live preview keeps its first `latched` verdict until the run is restarted (`session_view.lua`) |
| `detect.collapse` | `boxes: [{ x, y, width, height, confidence, kind?, corners? }]` (one space, top-left), `iou?` (0.45) | `{ keep: [bool] }` aligned with `boxes` — across models one object keeps its most confident box: a box whose IoU with a kept one exceeds `iou` drops, whatever the classes, unless it is under half that box's area with its centre inside; `corners` stand for the box by their bounds; text boxes (`kind` `ocr` / `ocr:…`) always stay |
| `detect.class_ids` | `catalog: [{ label, vision_model_id }]`, `detections: [{ label, vision_model_id }]` | `{ index: [n] }` aligned with `detections` — the 1-based position in `catalog` of the first class on the same model whose label has the same `class_match.key` (case, outer space and space vs `_` ignored: `a_1 lower` is `a_1_lower`), `0` for none; one call per detect request, every model's boxes and catalogs together (server `POST /detect`: `registrator::catalog_class_ids`) |

`ReportEntry` = `{ id, name, bucket: "ok"|"missed"|"incorrect_object"|"misplaced"|"extra"|"incorrect_values", mismatches: [{ expected, seen?, delta_mm?, delta_deg? }], routine?: "presence"|"spatial"|"both", confidence?, matched_label?, zone_owner?, zone_hex?, is_zone_tip }`. `report.build` merges Presence and Spatial rows (a shared id keeps the Spatial outcome), adds missing text rows and catalog-named extras, promotes overlay failures, then splits rows by zone. `sections` = `[{ id, zone, hex?, entries }]` — `entries` are 1-based indexes into `entries`, zones first, then `other` and `extra`.

Run ops (`session_run.lua`): `state` and `window` are opaque — hosts hand back what the last op returned. `run` = `{ needles, zone_ids, views: [{ id, await }], presence, spatial, objects: [{ id, routines, group?, wrapper?, anchor?, classes?, texts?, inner_classes?, inner_texts? }] }`; `rules` = `{ window, miss_hold, view_dwell, next_view, anchor_timeout, finish, text_reads: "frame"|"window"|"view" }`; `snapshot` = `{ phase: "reading"|"awaiting_view"|"next_view"|"searching_anchor"|"anchor_missing"|"scored", verdict?, view_id?, views_done: [{ view_id, result, verdict?, took? }], result?, took?, finishable, rescannable, reopenable }`, each shown row stamped with its `verdict.lines` outcome, routine, group and group outcome.

## `registration.lua` `register_with`

`{ "op": "register_with", "transform": { "tx", "ty", "a", "b", "c", "d", "px", "py" }, "detections": [ /* Detection or Frame[] */ ] }` → `{ "registered_detections": [ /* same as a registration run */ ] }`. Uses this file's `register_detection`.

