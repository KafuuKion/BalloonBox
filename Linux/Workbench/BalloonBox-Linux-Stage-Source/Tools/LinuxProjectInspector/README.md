# BalloonBox cloud project inspection

Read or extract the saved image from a project on Linux without opening the macOS app.
This does not render the 3D scene, verify macOS Quick Look, or edit the project.
By default the CLI emits only format, scene byte count, embedded-original presence, and
saved preview metadata; it does not print scene data or export the original photo.

Install Swift 6.2 or later, plus the OS zlib and OpenSSL development headers
(`zlib1g-dev`, `libssl-dev` on Debian/Ubuntu). From the repository root:

```sh
swift test --package-path Tools/LinuxProjectInspector
swift run --package-path Tools/LinuxProjectInspector balloonbox-project scene.bbprojgz
swift run --package-path Tools/LinuxProjectInspector balloonbox-project scene.bbproj --preview /tmp/scene-preview.png
```

The external preview is copied as stored; it is not resized, tone-mapped, or re-encoded.
An output file will not be overwritten. The CLI's read-only legacy JSON recognition
is structural; validating legacy scene schemas remains the app’s responsibility.

The package compiles the app’s existing `ProjectAttachmentArchive.swift` directly
through a source symlink. macOS continues using CryptoKit and the usual replacement
directory. Linux uses system OpenSSL for the same streamed SHA-256 and a private
same-volume staging directory for atomic replacement. There is no remote dependency.

This increment was prepared against the unmodified archive source blob
`583533f509aaf02a3a95b639ad7a3f971996dffa` recovered from the private
`5c7dcf7` Git bundle. It is not a reconstruction of that bundle’s entire checkout or of the latest app.
The fixtures use the production writer; they are not personally sourced user projects.

## Linux desktop window

Install the system Qt Python binding (`python3-pyqt5` on Debian/Ubuntu).
Build the Swift executable once, then run the read-only preview window:

```sh
swift build -c release --package-path Tools/LinuxProjectInspector
/usr/bin/python3 Tools/LinuxProjectInspector/desktop/balloonbox_preview.py
# Or open directly:
/usr/bin/python3 Tools/LinuxProjectInspector/desktop/balloonbox_preview.py scene.bbprojgz
```

Ctrl+O selects a project. F switches between fitting (never upscales) and
original pixel display with scrollbars. The footer reports the saved image size,
source, and SDR status. The local Swift executable provides metadata and the
untouched PNG in one nonblocking call. A project with no saved preview, a damaged
project, and an unreadable snapshot have separate views. The shell does not
simulate, rerender, or edit the scene and does not read assets referenced by it.

### Static GLB

Choose **打开静态 GLB** in the preview window to open a separate geometry
inspector. It reuses VTK’s GLB importer and EGL renderer with native Qt
controls. Drag to orbit, scroll to zoom, and use the front, side, and
under-mouth views to inspect without writing the asset. X/Y/Z in the footer
are the original mesh extents in millimetres; the camera fits by changing
the view, not by scaling the asset.

The renderer requires a Python environment with an EGL-capable VTK version
(9.4+). If that environment differs from the Qt Python, set `BB_VTK_PYTHON`
to point to its executable before launching the preview. You can also run:

```sh
/usr/bin/python3 Tools/LinuxProjectInspector/desktop/static_asset_viewer.py static.glb \
    --render-python /path/to/vtk-python --mouth existing-mouth-record.json
```

An authored `MouthAnchor` with an explicit inward direction is used directly
from the selected glTF scene, including its parent transforms. An external mouth
record must identify these exact GLB bytes by SHA-256, as the r866 source/carrier
record does. The marker is an inspection overlay rather than new mesh geometry.
Without an unambiguous authored anchor or a matched record, no mouth is inferred.
This is a static geometry inspection light, separate from the production
renderer, authored optical approval, photography, and physics.

In **同尺度对照**, add a second GLB to use the same camera orientation and
world-to-pixel scale in both panes. When both models have a confirmed mouth
anchor, **按真嘴位置对齐** moves the cameras so each actual anchor projects to
the same point in its pane. Neither model is resized, repositioned in its
source file, or patched. Use the status bar for each exact source size.

**取景 → 保存取景 PNG** saves the completed displayed frame and the matching
camera settings in ordinary PNG metadata. Open the intended source GLBs and
use **读取取景参数** to apply that view again. The PNG does not embed the source
assets or open files by itself; it is not a BalloonBox scene or a .bbproj.

### Independent static stage

Layered PSD can optionally include the background photograph's EXIF using
the same last-confirmed privacy choice as JPEG and photographic HDR.
The first export defaults to off, and cancelling the save does not change
it. The PSD records a standard EXIF resource ([Adobe PSD file format](https://www.adobe.com/devnet-apps/photoshop/fileformatashtml/))
with the new canvas dimensions and upright orientation. It preserves the
original capture fields, not source thumbnails, storage offsets, or an
sRGB tag that would conflict with the PSD's linear Display P3 profile.

Left-click the model in the viewport to make it the active object in the
list, or Ctrl+left-click to add or remove it from the selection. A plain
click on the stage background clears the selection. Picking uses the
renderer's scene geometry, so a visible model behind a real hole can be
selected through it; bounds and selection outlines do not intercept the
click. The existing handles, anchor drags and camera shortcuts take priority.

**静态摆位** opens a separate Linux workspace with a 3D object list. Add local
GLB, VRM, or supported static mesh USDZ instances, select and translate
them in millimetres or rotate each axis in
degrees around the original bounding-box centre. Inspect authored material
factors or remove the selected **instance** without touching the original asset.
Use **视角导航** to switch the stage's mouse controls:

- **Blender** (default): middle drag or Mouse4 drag orbits; add Shift to
  pan and Ctrl to zoom. Plain left drag is free for editing.
  [Blender viewport navigation](https://docs.blender.org/manual/en/5.2/editors/3dview/navigate/navigation.html)
- **Maya-style**: Alt+left drag orbits, Alt+middle or Alt+Mouse4 drag
  pans, and Alt+right horizontal drag zooms the orthographic view.
  [Maya camera navigation](https://help.autodesk.com/cloudhelp/2026/ENU/Maya-Basics/files/GUID-941480C1-9BDA-4DB3-8EA8-113A0D6FAF1F.htm)

The wheel zooms in both modes. When the viewport has focus, Shift+arrow orbits,
Ctrl+Shift+arrow pans, and +/= or − zooms without adjusting focal length.
The JPEG save dialog and other focused inputs keep their own keys.
Change the middle-button alias from Mouse4
to Mouse5 or turn the alias off in the same menu. These preferences are
remembered separately from scenes. The ordinary numeric pose controls
are not affected. During selection, navigation or axis edits,
**快速摆位预览** uses a cyan outline or mouth mark at the latest requested
pose until the matching full frame is drawn. Material settings and mesh
precision are unchanged. Wheel zoom and orthographic pan reuse the latest
actual rendered object pixels immediately when they cover the new view. The
photo stays in place; moves that could expose missing pixels keep the
regular guide and queue the normal render. This is an intermediate display,
not a lower-resolution setting or a replacement for the final native frame.

Direct pan, orbit, mouse-drag zoom and wheel zoom submit on the next UI turn.
If rendering is busy, only the latest unsent camera waits; the positioning
guide continues to follow. Keyboard and ordinary changes use their usual cadence.

**画幅 → 编辑预览质量** offers the default **完整** preview, optional
**轻量几何**, and **拖动时轻量 · 松手完整**. In the last mode, a handle
still changes only its object; while dragging the camera with the mouse,
prepared reduced meshes can be drawn across the scene. The originals and
their graphics buffers remain ready for mouse release. Actors without a
prepared alternative still use the original. The preview dimensions, materials
and lights stay the same; final still previews, fit and export use the originals
in this mode. The independent worker prepares reduced meshes in session temp
storage without changing user assets. Motion keeps a regenerable cache of the
latest prepared scene's self-contained GLB alternatives in the user cache
directory. Reopening the same byte-identical sources can skip topology
preparation. A new, missing or incompatible input uses its original geometry
while the ordinary preparation runs. The cache is not part of the scene file
or an export. The most recent profile is remembered.
Use **临时检查完整原稿** or Ctrl+Shift+I to temporarily check the original.
None of these choices changes the saved output frame.

For a loaded, selected object, drag an axis tip to move it or a ring to
rotate it. **操作手柄** switches between translation and rotation and has a
remembered option to show both. Left-drag is reserved for the picked handle,
while middle/side-button navigation and the numeric axis fields still work
independently. One handle drag is one undoable edit. Axis handles, anchors
and view navigation follow the release position even if the final mouse
move was not delivered separately. Releasing at the same position does
not apply the move twice. The handles are guides in the editor only and
are not drawn into exported PNGs.

For any loaded object, **从物体中心创建锚点** starts a placement marker at
its original mesh pivot. **从真实气嘴创建锚点** remains available when the
source provides an authored mouth. Drag an enabled marker to move the
object with it. Turn **启用锚点** off to reposition only the marker,
then turn it back on to attach at its new position without jumping. The
anchor follows later object transforms when enabled. Moving only a detached
marker doesn't invalidate surface-check results; moving the geometry does.
**移除锚点** clears only the selected object's marker, whether enabled or
parked, without moving the object. Undo restores the original marker and
its enabled state. After removal, bind again at the centre or at the
authored mouth if the model provides one.
Anchor edits are undoable and saved in the independent .bbstage alongside the object; this is
static placement, not a soft-body constraint or local force simulation.

Use **工作区** to move or resize the object and property docks around the
viewport, show either dock, or hide both with **专注视图**. Save the current
arrangement under a name and switch via **命名布局**. The window also restores
the last layout from a normal close. Named layouts and the last arrangement
are local preferences; switching layouts does not edit the scene or camera.
Explicitly saving a .bbstage remembers that scene's selected object group and
active object separately, so a later export starts from the same group.
Earlier files without this optional group keep their single active selection.

Open **历史记录** from the toolbar or the workspace menu. The highlighted
row is the current step. Click an earlier or later row to undo or redo several
edits at once, including orbit, pan, zoom, lens, fit and object edits in
their original order. A completed camera drag or phased scroll gesture
is one entry; individual notched wheel events are separate. Navigation
still draws while moving. Undoing a camera step leaves object pose and
selection alone, and undoing object placement leaves the camera alone. **保留步数** sets how many steps a newly opened scene can
keep (0 is unlimited), without deleting the current scene's history. History
records the current static editing session, not physics or a saved .bbstage.

**灯光** opens a separate panel. Add, select or remove point lights; each
can be switched, positioned, tinted and brightened without selecting a model.
These edits use the same scene history and are saved in .bbstage. They light
the actual viewport and rendered PNGs; the original baseline light kit stays
in place. This stage uses relative preview lighting, not HDR or photometric
studio output.

**检查相交** checks the current mesh surfaces in a separate worker. Reported
objects get marks in the list and viewport, with no modal choice and no
automatic move. Their boxes are only visual marks, not the test itself:
the [VTK surface filter](https://vtk.org/doc/nightly/release/9.6/html/classvtkCollisionDetectionFilter.html)
checks actual original triangles. The worker queries the other object's
conservative bounds in the dense mesh's local space first, reusing that
source's index within the check. The box alone never reports an intersection.
Editing invalidates the result. Re-run manually, or enable **摆位后自动检查**
to check edited objects against the scene once a placement is committed.
It does not check during a drag or on camera changes. Unchanged pairs retain their confirmed warnings
when an unrelated object moves; moving either participant invalidates
that pair until its updated geometry is checked. Corrections clear
stale marks; **取消检查** stops the current operation, and switching the
option off stops automatic checks. These are still static surface results,
not complete containment, tangency versus penetration, or simulated contact.

**检查完全包覆** is an optional static diagnostic. After checking original
triangle crossings it reports complete containment only for a single
confirmed closed boundary. A torus's central hole is not part of its
enclosed volume. Open or ambiguous surfaces (including a mouth whose gas
chamber is not authored as closed) are reported as undecided when relevant.
The marks do not move any objects, change undo history, or gate any physics.
After a check reports pairs, open **定位检查结果** in the status bar to
identify both instances and frame their original bounds. Pair entries
distinguish surface intersection, closed containment, and unresolved
containment (including an authored open mouth). The camera move is
undoable; it keeps the chosen lens and leaves the objects and selection
unchanged. Edit a placement to clear the obsolete results.
Use **Ctrl+Shift+L** to reach the results from the keyboard without creating
a new check. After locating a pair, **Ctrl+Shift+E** lets you pick either
member and immediately type its X translation in the existing properties
panel. Use the arrow keys and Enter to choose; Esc leaves the edit alone.

Drag one or more supported local models onto the viewport, or use **添加模型**. One batch
adds all successfully read items as one undo step. An unreadable or
unsupported file remains out of the scene and is named in the result. The
same original bytes are skipped by default, even under a different path;
turn on **允许重复为独立实例** to add a distinct instance. Project drops do not
replace the current stage.

Drop one or more portable `.vrm-pose.json` records onto the viewport, or use
**恢复 VRM 姿势与表情…**. Models and portable poses may also be dropped
together: the pose chooser can target models in that drop before anything
is committed. Cancel or a failed pose keeps the existing scene unchanged.
The accepted models and poses are a single undoable edit. A replacement of
an existing pose or expression asks for confirmation and names the affected actor. Set
**BB_VRM_POSE_TOOL** to the existing
portable Swift restore executable (or its `launch.sh`). The tool matches
the exact original model fingerprint and reserves any exact recorded
instance IDs before matching other records in the batch. When more than
one unassigned same-source actor still matches, choose one. The restored actor keeps the original
asset, position and rotation: only the authored local pose and mesh
expressions form the new visible snapshot. Its existing textures and UVs
are reused while native VTK samples the geometry; no derived GLB is kept.
The independent `.bbstage` saves the small pose values and needs the same
tool and unchanged source VRM on reopen. This is not `.bbpose`, MToon or
hair physics; the snapshot's mesh expressions are not edited separately.
In the selected character's inspector, **保存所选人物姿势与表情…** writes the
current authored pose and visible mesh-expression weights to a portable
`.vrm-pose.json` file. It records the exact source fingerprint and the
selected instance ID, which keeps identical-source duplicates distinct on
restore. It does not copy the model or change the current stage.
Records with only expressions restore the live facial controls where the
renderer binds those author channels, so their weights can still be
tweaked. Other records restore the sampled snapshot.

When no original-source actor remains, the portable pose import lets the
user pick another available VRM. It presents the shared humanoid
rotations and declared equivalent preset mesh expressions, and lists
what will not transfer. [VRM's normalized rotation conversion](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm_animation-1.0/how_to_transform_human_pose.md)
rebases each rotation on the target's authored rest orientation; it does
not copy glTF node indices, custom expressions, or spring bones. Newly
saved portable records include that semantic information. For an older
local-rotation-only record, choose its original VRM to read its basis;
the original need not be imported into the scene. Only the listed
properties on the selected target change, with the whole operation
undoable. This is not native `.bbpose`.

Right-click a loaded object row to export a transparent SDR PNG of that
instance in the current camera and pose. Choose **当前画幅** to retain the full
canvas or **裁到物体** for the visible alpha bounds in that view. Neither mode
draws other objects (including where they would occlude the target), selection
marks or mouth guides. The crop does not reframe or rescale the object; if
it is outside the view, a crop is not written. Export does not change the
scene, selection or undo history.

Isolated transparent PNGs use the enabled lens effect of the current or
chosen saved camera. The full and cropped versions retain the same
transparent defocus; cropping uses the rendered alpha, not the sharp mesh
outline. Switch lens effects off in that camera for a sharp object cutout.

Choose **只导出在场景中可见的部分** instead when the unselected objects
should still hide the selected object but should not appear in the PNG.
Single, merged or separate output keeps that same camera; use the full
frame or crop to the remaining visible pixels. An unselected transparent
foreground reduces the rear object's visible alpha without adding its
own color if the true layers have separable depth. Interleaved depth or
transmission/refraction are not reconstructed. Each separate visible PNG
is already occluded against the scene; use isolated layers to freely
reorder them, rather than stacking these premasked exports as if they
were unoccluded. Neither route includes the photo background or marks.
This visibility-matte route stays sharp; it does not resample unselected
occluders across the aperture. At an opaque inter-object edge, real
subpixel first hits retain only the selected objects' visible coverage
and color. Tight crops include those partially covered selected pixels.

The **画幅** menu shows the output pixels and the current preview-sampling
pixels separately. The initial output matches the viewport's actual device
pixel size. After resizing the window, the same frame is fitted inside it
without stretching or reframing the scene. **手动分辨率** overrides that
frame; **应用窗口尺寸** takes the full current viewport area before letterbox
margins, in device pixels, not the outer window or logical pixels. **导出场景
PNG** renders all objects at the chosen output size. Full-frame object exports
share that exact size; tight crops are taken from those pixels. A display
sample never sets the export resolution.

Under **画幅 → 背景图**, import a PNG or JPEG backdrop. The image fills the
fixed camera frame by centered crop without stretching, with no depth or
lighting inference. A scene PNG includes it; single-object, combined and
separate transparent exports never do, even if all objects are selected.

The **保存独立静态场景 → 内嵌背景原文件** option explicitly includes the
original background bytes (and an available linked sparse depth edit)
inside this independent `.bbstage`. New link-only projects do not copy
their photo. A moved portable file can reopen the same exact HEIC pixels,
original HDR/EXIF data and retained relative depth without its old external
photo path. Model and external projection links are still separate. The
photo is not re-encoded. Embedded metadata does not override the separate
export EXIF choice, and removing the only usable original requires relinking
its actual external source first. This is not a `.bbproj` or Finder feature.

If you save or choose Save As while added models are still loading, the
workbench waits for that import before writing. Canceling the import
does not save the earlier scene by mistake. The import remains one undo
step, whether or not you save the result.

Use **画幅 → 背景图 → 另存内嵌背景原文件…** if the portable scene holds the
only original. It writes the intact original in its original format to a new
file, including any source HDR, depth and EXIF (which may include location),
independently of the rendered-export EXIF preference. It does not relink or
edit the scene, and never overwrites. The existing **重联原背景图…** can then
link the extracted byte-identical file; a normal Save can omit embedding
if a smaller link-only scene is wanted.

A linked verified Apple gain-map HEIC can also show **HDR 高光预览（映射到
SDR）**. It starts on, compares the HDR-derived SDR presentation with the
original SDR base, and only redraws the displayed background. The Linux Qt
surface remains SDR; the camera, source, auxiliary depth, saved scene,
lighting suggestion, and all exports keep their own original settings.
If the supported gain or companion is unavailable, the existing SDR
preview remains usable and this comparison is unavailable.
The backdrop edit is undoable. The independent .bbstage saves a relative
path and exact original SHA-256, not an embedded copy. If the source is
missing or has changed, the preview warns and scene export does not
silently omit it. Relink the original or remove/replace it. This is an SDR
preview and export, without a promise of HDR or EXIF retention.

Drop one PNG, JPEG, or supported HEIC/HEIF onto the viewport to use it as
the background. The dialog names the file and offers the same EXIF focal
length checkbox as the menu. It is on when the photo metadata companion
is configured; uncheck it to keep the camera. Background and focal length
are separate Undo actions. Replacing a background does not silently reuse
its depth correction or photo references; Undo can restore them. Drop a
photo separately from models or scenes.

### Open the separate depth editor from a scene

**画幅 → 背景图** also accepts HEIC/HEIF when `heif-convert` is installed.
The stage decodes a temporary SDR preview and saves only the original file
reference. It does not edit, copy into the project, or replace that original.

With the independent BalloonBox depth window installed, set `BB_DEPTH_EDITOR`
to its `launch.sh` (or executable) and `BB_DEPTH_WORKER` to its compiled
`photo-depth` helper before launching the stage. **在独立窗编辑原照片深度…**
opens the stage's exact original HEIC and any previously associated record.
**导入同源深度修正…** asks the same Swift helper to decode the source and
restore the external `.depth-edit.json` before accepting it. This is one
undoable scene edit; no external save is applied automatically. You can
also drop a single `.depth-edit.json` onto a scene with its original HEIC
already open. It uses the same validation and Undo, without opening a file
picker. A record does not replace the background photo. To retain the
ability to reopen either depth version, save revisions as separate records.
If the original photo or the saved correction has moved, the status bar
offers **重联原背景…** / **重联原深度修正…** in the order needed. Choose the
same bytes at the new path; the original camera, frame, correction and
stored photo references are kept. A genuinely different photo is not a
relink: use **替换背景图** to choose it explicitly without applying the old
photo's correction or reference points. Similarly, **导入同源深度修正**
starts a new revision; it does not transfer the old points to another
record. These are undoable scene actions.

The stage stores the record's own relative path and fingerprint separately
from the background. The static stage still shows the original SDR backdrop:
the corrected depth, any projection image and their occlusion preview remain
in the independent editor. This does not change production project formats.

With `BB_DEPTH_HDR_EXPORT` pointing to the independent HDR depth export
`launch.sh`, the same menu offers **导出修正后的 HDR 背景／摄影合成 PNG…**.
Choose a destination. A saved projection requires locating the exact source
PNG recorded by the photo editor. This outputs the original HDR photo framing
with its verified depth correction (and only that recorded projection, if
present). It does not use the static stage's objects, lights, lens, or frame,
and it leaves **导出场景 PNG…** unchanged. The compatible writer encodes
16-bit P3/PQ and preserves edits in BalloonBox-specific relative-depth data;
it is not the Apple Photos/lock-screen auxiliary depth format.

To export **导出带修正深度的 HDR HEIC…** from the same menu, install the
independent HEIC companion and, once, set `BB_DEPTH_HEIC_EXPORT` to its
`generate.sh`. The companion's own setup describes its HEVC and Swift
dependencies; its source and the original photo are not part of this stage.
The dialog offers full-photo Display P3/PQ 10-bit 4:4:4 (keeps prepared
10-bit color codes by default) and a BT.2020/PQ Main 10 4:2:0 device
candidate. Numeric color quality is remembered per profile; the original
capture EXIF toggle is remembered separately. Both keep corrected depth in a
native HEIF auxiliary image independently of the color quality. Choose a new
filename; an existing path is not replaced. A recorded projection uses its
exact referenced PNG just as in HDR PNG export. The currently shipped
companion supports the tested original D84 sample and its corrections, does
not write a rendition gain map, and has not been verified in Apple Photos
or as an iPhone lock-screen wallpaper. The shipped companion already includes orientation support, so the same menu honors the D84
record's original orientation or its clockwise 90-degree edit, keeping
color and depth in the same final direction. No stage objects, lights,
lens, or selected output sizes are presented as part of this photo export.

For a selected actor, **画幅 → 背景图 → 拍摄所选物体到原照片（HDR）**
is a separate, manual registration route with the exact D84 background and
linked edit. The shipped optional companion supplies this worker. Build it once per
the [companion setup](../../../BalloonBox-Linux-Photography-Source/START-HERE.zh-CN.md)
and use the shared launcher to set `BB_REGISTERED_PHOTO_EXPORT`.
Render the selected
original geometry at the source-photo resolution and compare the colour and
real first-hit camera Z on the same pixels. Nothing is taken from the editing
viewport or an older linked PNG. The stage uses D84's 52 mm equivalent to
estimate a centered perspective, **not** calibrated physical photo pose or
intrinsics. Move the actor in the virtual stage, review its alignment in the photo, and click a near
and a far reference point on that same photo. The referenced disparities
come from the exact linked edit, with both source and corrected values
shown at changed points. Choose **按照片深度看遮挡** to preview which parts
of the actor the photo covers, or **只看原照片** when finding reference points.
The display is a quick composition preview from the same captured geometry,
depth and coverage, not a second render or an HDR color proof. It updates after
near/far edits without altering the photo or the selected output size.
Marks and values stay in the same photo coordinates. Near values are larger. Manual entry remains
available and a manually edited field removes its previous click marker.
**保留参考并返回** makes the reference values and any photo markers one
undoable scene change without an export. Clearing followed by Keep removes
them; cancelling discards only the current dialog changes. A confirmed
export also keeps the chosen references. Saving .bbstage writes the tiny
registration alongside the linked edit, and the same source-photo SHA,
depth-record SHA and orientation are required on reopen. Replacing the
photo or correction does not transfer the points to the new file. No
photo, extracted depth image, rendered output, or camera calibration is
embedded by this feature.
The photo's edited depth then occludes actual rendered pixels; visible
opaque actor hits contribute depth to the HDR PNG alongside retained photo
depth. This is the D84 candidate, not a general camera registration,
reflective/HDR actor rendering, or Apple-compatible auxiliary delivery.
It does not modify the scene, photo, edit or any external recorded projection.

For **导出 HDR HEIC…** in that same registration dialog, use the optional companion configured by the shared launcher.
The stage runs the registered
composition once, then passes the same full HDR PNG and its already
composed depth to the HEIC encoder; the temporary PNG is not published.
The original photo's capture EXIF choice and the same remembered color
profile/quality controls remain available. The P3/PQ 10-bit 4:4:4 profile
preserves the prepared 10-bit codes; Main 10 is a subsampled alternative.
The published HEIC contains the corrected photo and visible actor disparity
in one real auxiliary image, without identifying it as Apple lock-screen
compatible. HDR PNG remains available without that HEIC companion.

**画幅 → 镜头** defaults to the original orthographic view. A focal-length
preset or a manual value switches to perspective with a common 36 mm
horizontal reference gate. It changes the view angle at the same camera
position, independently of gesture zoom (which can still crop the chosen
view). The whole-frame aspect sets vertical coverage, but neither changes
the lens nor distorts the 2D backdrop. Lens changes are individually
undoable, saved together with the chosen frame in .bbstage, and applied to
scene and transparent renders.
This is equivalent framing, not reading EXIF or simulating depth of field.

Use Ctrl or Shift to select multiple object rows, then right-click one of
those rows. **合并导出** draws the selected instances together with their
original depth order. **逐件导出** asks for a folder and writes a separate
PNG for each instance from the same camera and canvas; other selected models
cannot hide it in its own file. Both modes support the full canvas and alpha
crop. For a batch, occupied filenames receive a numbered suffix rather than
being overwritten. **PNG 压缩（无损）** in the object's context menu or the
**画幅** menu chooses fast, balanced (default), or smaller writes. All three
retain the same pixels, alpha, and dimensions. The last choice is an app
preference, not part of the stage, and applies to the entire next batch or
scene PNG. **移除所选物体**, Delete in the list, or the context
menu remove the selected instances as one action. Undo restores their prior
IDs, poses, order and selection; the unselected objects and camera are kept.
Right-clicking an unselected row acts on that row alone. The current row
still owns pose and part controls.

Moving an object updates its live mouth readout without resetting the list,
the selected material control, or the list's scroll position. Deleting and
undoing objects keep surviving rows and the visible scroll anchor.

During a continued axis-handle or bound-anchor drag in an opaque scene,
the viewport reuses already rendered stationary objects and depth-composites the genuinely
re-rendered moving object at the same editor resolution. Only the object's
screen region is read back and patched into the shared frame; the old
region is restored from the stationary render. The same old and new areas
are copied and composited onto the Qt-owned preview, not the entire photo
backdrop again. The last rendered raster remains available for affine
navigation; a frame whose base no longer matches is drawn in full. This
does not change preview dimensions or geometry quality. Moving only a
detached anchor keeps the existing marker-only updates. The first motion,
the settled release and all exports take the normal render path. Blended
materials and the separate mouth overlay also keep the normal render path.

**画幅 → 导出分层 PSD…** uses the current camera, lamps and export canvas,
not the editor preview size. It writes each object instance's own original
SDR render and intrinsic alpha, plus an enabled editable mask from the
scene's real first surface. Hidden pixels remain editable if the mask is
turned off. A loaded photograph is the bottom layer, otherwise the canvas
starts transparent. The hidden depth layer is camera-relative (nearest is
white, no geometry is black); it is not the background photo's depth.
The 32-bit linear Display P3 PSD reuses BalloonBox's recovered PhotoPSD
writer (original blob `4ccc8b2b486b50b44aa9f832060773948f9e7df6`, Linux port
from `9916ac8`). Two blended objects are kept in separate layers when overlapping image
supports have disjoint camera-depth ranges, so their visible fragments
have a fixed front/back order. Each object retains straight
source color and intrinsic alpha; editable masks carry only hard occlusion.
Partly covered rear colors remain in their own layers, not baked into the
front object. Scene depth uses a separate real depth draw that retains alpha
holes. An opaque object can be in front in one part of the image and behind
elsewhere: a true nearest/farthest transparent depth draw assigns its
occlusion per pixel, using an editable mask without changing its original
alpha. If an opaque surface is between transparent fragments along a ray,
or two overlapping transparent objects cannot be put in a fixed order,
export stops without changing an existing target. This is the native Linux
SDR stage, not optical transmission, HDR, or Apple auxiliary depth.

USDZ reading additionally requires the selected renderer Python to provide
OpenUSD (verified with `usd-core` 25.11 on the same Python ABI as VTK EGL 9.6.2).
The static mesh path reads the composed default meshes in the original package
without conversion. It applies the authored linear units, Y/Z up axis and
parent transforms before reporting the original size in millimetres. It uses
constant display color/opacity or simple bound UsdPreviewSurface diffuse,
roughness, metallic and opacity, and preserves authored polygon connectivity.
It is not a full USD renderer: animation, skinning, texture networks, general
face-material partitions, subdivision and face-varying normals are out of scope.
For the exact Notes A dual-material preset, the separate verified path keeps
the original packaged scene, face IDs and bindings; its comparison props are
not inserted in the workspace.
Choose **主体膜**, **气嘴卷边**, or **真实气嘴** in the inspector to see separate
material regions or the real transformed mouth point and inward direction.
Missing OpenUSD does not disable GLB or VRM. Neither path writes to the model file.
For other supported static USDZ files, the stage also reads a single
explicitly authored `MouthAnchor` transform with a
`balloonbox:intoBodyDirection` vector, with the same units and up-axis
conversion as its mesh. Unmarked or ambiguous assets do not get a
guessed mouth.

The verified Notes exact-OPEN GLB carriers expose the authored inner film,
outer film, roll/entry and mouth separately. The renderer matches original
triangle connectivity to its imported actor, rather than trusting actor order
or taking a shared vertex buffer as the bounds of the roll. This path uses
NumPy when the exact carrier is recognized. Ordinary GLBs continue to load
without NumPy or these additional role claims.

Import a VRM as a static character through **添加模型…** or by dropping it
in the viewport. In the active object's properties, **人物表情（网格）**
lists the file's authored mesh expressions. Pick one and commit its weight with
Enter or by leaving the field; zero clears that expression, leaving the others
unchanged. The edit affects only this instance, including when two instances
reference the same source, and is undoable. A saved .bbstage keeps each
instance's weights and exact source reference, not a copy of the character.
The verified reference files are [Alicia Solid, © DWANGO](https://github.com/vrm-c/UniVRM/blob/master/Tests/Models/Alicia_vrm-0.51/AliciaSolid_vrm-0.51.vrm)
and [Twist, © pixiv](https://github.com/vrm-c/vrm-specification/tree/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample).
This independent editor applies position/normal morphs, not expression-driven
material changes, animation, dynamic hair, or production pose files.
The VRM glTF fallback preserves the base-color texture alpha for authored unlit
BLEND primitives without vertex colors, verified on Alicia's original hair and
eyelashes. It does not implement MToon render queues or shading.
Static intersection checks report skinned characters as not checked.

Commit an axis field with Enter or by leaving it. A continuous adjustment is
one action. Use Ctrl+Z and Ctrl+Shift+Z (or Ctrl+Y) to undo or redo the axis
edit, object addition or object removal. Undo restores the object identity,
pose and selection. Camera navigation is independent of the object history.

```sh
swift build -c release --package-path Tools/LinuxProjectInspector --product balloonbox-stage
/usr/bin/python3 Tools/LinuxProjectInspector/desktop/static_stage.py \
    --render-python /path/to/vtk-python
```

Saving writes a dedicated `.bbstage` through Swift, retaining the current IDs,
order, metre translations, rotations, camera and selection with relative local
file references. First-version files open with zero rotation. The edit history
is local to the open session and does not go in the saved stage. The stage
records the exact source fingerprint when a model is loaded. Missing sources
and different files at an old path keep their object records and poses, but
do not render in place of the original. Select the missing record and use
**重联原模型** to find a byte-identical GLB, VRM or supported USDZ. That changes only this
object's source path and is one undoable action.
When several missing instances use the same original fingerprint,
**重联同源的 N 个失链实例…** finds the original once and updates their
references together. Their individual placements, anchors and current
selection are retained, and references that are already working do not
move. The single-instance action remains available.
For several different originals, **重联多个缺失原模型…** accepts multiple
files in one picker. Exact bytes and model type, not the filename, match
the missing references, so renamed originals work. Only verified matches
change; unmatched instances keep their saved poses and anchors. The
successful group is one undoable edit.
Each VRM instance is restored with its own saved state. If its bone pose
cannot be loaded (for example, the VRM companion is not enabled), it is
listed as not relinked and keeps its original reference and pose. Other
recoverable instances can still be relinked by the same action.

Move related files together to preserve their relative paths. An older stage
without fingerprints records them when the referenced sources have been
loaded and the stage is saved again; if a source is already missing it does
not guess by name. This format neither reads nor writes the production
.bbproj scene schema or represents physics or animation.
