"""Native VTK/EGL stage of local GLBs. Instance moves do not write asset transforms."""
from contextlib import contextmanager, nullcontext
from dataclasses import dataclass, field, replace
import hashlib
from itertools import chain, product
import json
import math
import os
import struct
from pathlib import Path
import sys

from vtkmodules.vtkIOXML import vtkXMLPolyDataReader
from vtkmodules.vtkFiltersSources import vtkLineSource, vtkOutlineSource, vtkSphereSource
from vtkmodules.vtkRenderingCore import VTK_PBR, vtkAssembly, vtkLight, vtkPropCollection, vtkPropPicker, vtkRenderer
from vtkmodules.vtkRenderingOpenGL2 import vtkEGLRenderWindow, vtkTextureObject
from stage_gltf_source import gltf_identity
from stage_folder_relink import relocated_sources, relocated_type
from static_asset_renderer import EGLSurface, colored_actor, embedded_mouth, emit, glb_document, open_glb
from stage_camera import depth_at, film_basis, fit_scene_bounds, lens_angle, vertical_half_span, view_basis
from stage_environment_render import SceneEnvironment
from stage_preview_pixels import PreviewReadback
from stage_occlusion_aa import still_opaque_occlusion, visible_selection_png
from stage_rigid_drag import RigidDrag
from stage_stationary_seed import StationarySeed
from stage_selection_raster import SelectionRaster
from stage_vrm_pose import apply_sample, pose_previews


from notes_exact_stage_roles import read_authored_roles


MATERIAL_LABELS = {"EditableBody": "主体膜", "EditableRoll": "气嘴卷边"}


@dataclass
class Instance:
    path: Path
    source_sha256: str
    provider: object
    group: vtkAssembly
    materials: list
    parts: dict
    mouth: tuple | None
    proxy: dict
    original_parts: tuple
    material_actors: dict
    avatar: object = None
    expression_names: tuple = ()
    display_lod: tuple = ()
    portable_pose: dict | None = None
    lod_mappers: dict = field(default_factory=dict)
    reusable_mesh: bool = False
    applied_materials: dict = field(default_factory=dict)

    def apply_materials(self, requested):
        if requested == self.applied_materials:
            return
        for material in self.materials:
            slot = material.get("appearanceSlot")
            if slot is None or (slot not in requested and slot not in self.applied_materials):
                continue
            values = {**material, **requested.get(slot, {})}
            prop = self.material_actors[slot].GetProperty()
            prop.SetColor(*values["rgb"])
            prop.SetMetallic(values["metallic"])
            prop.SetRoughness(values["roughness"])
        self.applied_materials = requested

    def clone_static_mesh(self):
        group = vtkAssembly()
        group.SetOrigin(self.proxy["pivot"])
        actors, mappings = {}, []
        for original, master_mapper in self.original_parts:
            actor = original.NewInstance()
            actor.ShallowCopy(original)
            # Copy each instance’s rendering state, not its read-only mesh buffers.
            # An instance may currently be displaying a different LOD or use a
            # different pose, material override, or visibility at draw time.
            mapper = master_mapper.NewInstance()
            mapper.ShallowCopy(master_mapper)
            actor.SetMapper(mapper)
            prop = original.GetProperty().NewInstance()
            prop.DeepCopy(original.GetProperty())
            actor.SetProperty(prop)
            if back := original.GetBackfaceProperty():
                prop = back.NewInstance()
                prop.DeepCopy(back)
                actor.SetBackfaceProperty(prop)
            group.AddPart(actor)
            actors[original] = actor
            mappings.append((actor, mapper))
        clone = replace(self, group=group, parts={key: actors[value] for key, value in self.parts.items()},
                        original_parts=tuple(mappings), display_lod=(), lod_mappers={},
                        material_actors={key: actors[value] for key, value in self.material_actors.items()})
        clone.apply_materials({})  # Importing a new instance uses the authored appearance.
        return clone


def static_embedded_glb(path):
    try:
        document = glb_document(path)
        return (bool(document) and not any(document.get(key) for key in ("animations", "skins", "textures"))
                and all(item.get("uri", "data:").startswith("data:") for item in document.get("buffers", [])))
    except (OSError, ValueError, TypeError, AttributeError, struct.error):
        return False  # A non-shareable asset still goes through the original importer.


def point_in_stage(group, position):
    return group.GetMatrix().MultiplyPoint((*position, 1.0))[:3]


def bounds_in_stage(group, b):
    corners = [point_in_stage(group, (x, y, z)) for x in b[:2] for y in b[2:4] for z in b[4:6]]
    return tuple(value for axis in zip(*corners) for value in (min(axis), max(axis)))


def can_cover_pick(renderer, group, x, y):
    """Reject only props whose projected extent cannot cover the pick pixel."""
    bounds = group.GetBounds()
    if bounds is None or any(bounds[i] > bounds[i + 1] for i in (0, 2, 4)):
        return True
    screen = []
    for corner in product(bounds[:2], bounds[2:4], bounds[4:6]):
        renderer.SetWorldPoint(*corner, 1)
        renderer.WorldToDisplay()
        u, v, z = renderer.GetDisplayPoint()
        if not (math.isfinite(u) and math.isfinite(v) and 0 <= z <= 1):
            return True  # Near/far plane or an uncertain extent: keep the exact picker.
        screen.append((u, v))
    xs, ys = zip(*screen)
    # A raster sample can straddle a projected edge. Account for the
    # original half-width of lines/points too; never use a box as a hit.
    pad = max((max(child.GetProperty().GetLineWidth(), child.GetProperty().GetPointSize()) / 2
               for child in group.GetParts()), default=0) + 1
    return min(xs) - pad <= x <= max(xs) + pad and min(ys) - pad <= y <= max(ys) + pad


class StageSurface(EGLSurface):
    def __init__(self, preview=None):
        super().__init__()
        self.preview = preview
        self.rigid_drag = RigidDrag(self) if preview is not None else None
        self.stationary_seed = StationarySeed(self.rigid_drag) if preview is not None else None
        self.window.SetAlphaBitPlanes(1)
        self.instances = {}
        self.local_visibility_active = False
        self.loaded_lod = {}
        self.user_lights = {}
        self.studio_lights = tuple(self.renderer.GetLights())
        self.studio_enabled = True
        self.environment = SceneEnvironment(self.renderer)
        self.environment_error = None
        self.renderer.AutomaticLightCreationOff()
        self.prepared = {}
        self.recently_removed = None
        self.identities = {}
        self.motion_sources = {}
        self.outline = vtkOutlineSource()
        self.highlight = colored_actor(self.outline, (1.0, 0.62, 0.20))
        self.highlight.GetProperty().SetLineWidth(2)
        self.renderer.AddActor(self.highlight)
        self.mouth_dot, self.mouth_line = vtkSphereSource(), vtkLineSource()
        self.mouth_actors = [colored_actor(source, (1.0, 0.62, 0.20)) for source in (self.mouth_dot, self.mouth_line)]
        self.mouth_actors[1].GetProperty().SetLineWidth(2)
        self.window.SetNumberOfLayers(2)
        overlay = self.mouth_overlay = vtkRenderer()
        overlay.SetLayer(1)
        overlay.SetInteractive(False)
        overlay.SetActiveCamera(self.renderer.GetActiveCamera())
        self.window.AddRenderer(overlay)
        for actor in self.mouth_actors:
            overlay.AddActor(actor)
            actor.SetVisibility(False)
        self.selection_raster = SelectionRaster(self, overlay) if preview is not None else None
        self.last_preview_selection = None

    def load_instance(self, path, expected=None, *, fingerprint=None, pose=None, sample=None):
        if not path.is_file():
            raise ValueError("原模型不在保存的位置")
        identity = fingerprint or self.asset_identity(path)
        if expected and identity != expected:
            raise ValueError("所选文件不是保存时的原件，原物体未替换")
        if pose is not None:
            if path.suffix.lower() != ".vrm":
                raise ValueError("便携姿势只能恢复到确切的 VRM 原件。")
            if sample is None:
                with pose_previews([{"id": "saved", "source": str(path)}],
                                   [{"id": "saved", "portablePose": pose}]) as files:
                    return self.load_instance(path, fingerprint=identity, pose=pose, sample=files["saved"])
        kind = path.suffix.lower()
        if kind in (".glb", ".usdz"):
            for template in chain(self.prepared.values(), self.instances.values()):
                if template.reusable_mesh and template.path == path and template.source_sha256 == identity:
                    return template.clone_static_mesh()
        parts, mouth, role_bounds, avatar = {}, None, None, None
        if kind == ".usdz":
            try:
                from stage_usdz import NOTES_A_SOURCE, open_usdz
            except ImportError as error:
                raise ValueError("此渲染 Python 未装入 OpenUSD；GLB 仍可使用") from error
            provider = open_usdz(path, identity)
            scratch = provider.renderer
            # Retain the previously verified paint order for the Notes preset.
            keys = ("EditableBody", "EditableRoll") if identity == NOTES_A_SOURCE else provider.actors
            parts = {key: provider.actors[key]["actor"] for key in keys}
            actors = list(parts.values())
            mouth = provider.mouth
            materials = [{"key": key, "name": MATERIAL_LABELS.get(key, provider.actors[key].get("name", key)),
                          "face_count": provider.actors[key]["data"].GetNumberOfCells(),
                          "binding": provider.materials[key]["actual_binding"],
                          "rgb": provider.materials[key]["actual_diffuse"],
                          "opacity": provider.materials[key]["opacity"],
                          "metallic": provider.materials[key]["metallic"],
                          "roughness": provider.materials[key]["roughness"]}
                         for key in parts]
        else:
            # A bad source stays in its scratch renderer, not in the stage.
            window = vtkEGLRenderWindow()
            scratch = vtkRenderer()
            window.AddRenderer(scratch)
            if path.suffix.lower() == ".vrm":
                from stage_vrm import open_vrm
                provider, actors, avatar = open_vrm(window, path)
            else:
                provider, actors = open_glb(window, path)
            materials = [{"rgb": list(prop.GetColor()), "metallic": prop.GetMetallic(),
                          "roughness": prop.GetRoughness()} for prop in (actor.GetProperty() for actor in actors)]
            if avatar is None:
                if authored := read_authored_roles(path, actors):
                    parts, mouth, materials = authored.parts, authored.mouth, authored.materials
                    role_bounds = authored.bounds
                else:
                    mouth = embedded_mouth(path)
        assembly = vtkAssembly()
        for actor in actors:
            scratch.RemoveActor(actor)
            assembly.AddPart(actor)
        expression_names = tuple(avatar.expressions) if avatar is not None else ()
        bounds = assembly.GetBounds()
        pivot = tuple((bounds[i] + bounds[i + 1]) / 2 for i in (0, 2, 4))
        if pose is not None:
            apply_sample(actors, path, sample)
            bounds = assembly.GetBounds()
            avatar = None  # Input sample already includes its exact authored expressions.
        assembly.SetOrigin(pivot)
        proxy = {"bounds": bounds, "pivot": pivot, "parts": role_bounds or {key: part.GetBounds() for key, part in parts.items()},
                 "mouth": [mouth[0], mouth[2]] if mouth else None}
        mappings = tuple((actor, actor.GetMapper()) for actor in actors)
        material_actors = {}
        if path.suffix.lower() != ".vrm":
            for index, material in enumerate(materials):
                # Named authored regions use their own bindings. An ordinary
                # GLB uses the source's primitive order, bound by its SHA.
                key = material.get("key")
                actor = parts[key] if key in parts else actors[index]
                prop = actor.GetProperty()
                if prop.GetInterpolation() != VTK_PBR:
                    continue
                slot = key if key in parts else str(index)
                material.update(appearanceSlot=slot, name=material.get("name", f"材质槽 {index + 1}"),
                                rgb=list(prop.GetColor()), metallic=prop.GetMetallic(), roughness=prop.GetRoughness())
                material_actors[slot] = actor
        return Instance(path, identity, provider, assembly, materials, parts, mouth, proxy, mappings,
                        material_actors, avatar, expression_names=expression_names, portable_pose=pose,
                        reusable_mesh=(getattr(provider, "reusable_mesh", False) if kind == ".usdz"
                                       else kind == ".glb" and static_embedded_glb(path)))

    def asset_identity(self, asset, *, retain_matches=None):
        if asset.suffix.lower() == ".gltf":
            return gltf_identity(asset)
        source = asset.resolve(strict=True)
        stat = source.stat()
        signature = (stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)
        key = self.identities.get(signature)
        if key is None:
            with source.open("rb") as stream:
                key = hashlib.file_digest(stream, "sha256").hexdigest()
            if retain_matches is None or key in retain_matches:
                self.identities[signature] = key
        return key

    def find_relocated(self, item, moved, folder):
        match = relocated_type(Path(item["asset"])), item["sourceSHA256"]
        if match not in moved:
            raise ValueError("所选文件夹中没有匹配的原件" if folder else "所选文件中没有匹配的原件")
        if (path := moved[match]) is None:
            raise ValueError("文件夹内有多份相同原件；请手动指定要保留的文件路径")
        if folder and (path.is_symlink() or not path.resolve().is_relative_to(Path(folder).resolve())):
            raise ValueError("找到的路径已不在所选文件夹内，未重联")
        return path

    def prepare_import(self, batch):
        if "staged" not in batch and not batch.get("keepPrepared"):
            self.prepared.clear()
        if "poses" in batch:
            return self.prepare_poses(batch)
        known = {instance.source_sha256 for instance in self.prepared.values()}
        if not batch["duplicates"]:
            for existing in batch["existing"]:
                if identity := existing["sourceSHA256"]:
                    # An existing actor is its saved or already loaded source,
                    # not whatever may now occupy its external path.
                    known.add(identity)
                    continue
                try:
                    known.add(self.asset_identity(Path(existing["asset"])))
                except (OSError, ValueError):
                    pass  # Older rows without a known source can still be missing.
        folder = batch.get("relocatedFolder")
        resources = []
        for item in batch.get("sceneResources", []):
            if "motionField" in item:
                try:
                    if self.asset_identity(Path(item["asset"])) == item["sourceSHA256"]:
                        continue  # Keep any working motion link, even if another copy was found.
                except (OSError, ValueError):
                    pass
            resources.append(item)
        moved = ({(kind, identity): Path(path) if path is not None else None
                  for kind, identity, path in batch["folderMatches"]}
                 if folder else relocated_sources(batch["relocatedSources"], batch["candidates"], self.asset_identity)
                 if "relocatedSources" in batch else None)
        good, bad = [], []
        for item in batch["candidates"]:
            path = Path(item["asset"])
            try:
                if moved is not None:
                    path = self.find_relocated(item, moved, folder)
                if path.suffix.lower() not in (".glb", ".gltf", ".usdz", ".vrm"):
                    raise ValueError("当前静态摆位导入 GLB、glTF、VRM 或静态网格 USDZ")
                key = self.asset_identity(path)
                if not batch["duplicates"] and key in known:
                    raise ValueError("同一原模型已在场景；如需独立实例，请明确允许重复")
                # A relink is only complete if this exact instance can be
                # displayed with its saved pose, not just as a neutral avatar.
                self.prepared[item["id"]] = self.load_instance(
                    path, item.get("sourceSHA256"), fingerprint=key, pose=item.get("portablePose"))
                known.add(key)
                row = {"id": item["id"], "asset": str(path), "sourceSHA256": key}
                if batch.get("replaceModel") == item["id"]:
                    row["pivot"] = self.prepared[item["id"]].proxy["pivot"]
                good.append(row)
            except (OSError, ValueError, RuntimeError, KeyError, IndexError) as error:
                bad.append({"id": item["id"], "reason": str(error)})
        result = {"transaction": batch["transaction"], "added": good, "skipped": bad}
        if resources:
            result["resources"], result["skippedResources"] = {}, {}
            for item in resources:
                kind = item["id"]
                try:
                    path = self.find_relocated(item, moved, folder)
                    if folder and self.asset_identity(path, retain_matches={item["sourceSHA256"]}) != item["sourceSHA256"]:
                        raise ValueError("原件在查找后已经改变，未重联")
                    if kind == "depth":
                        # Source the saved correction's exact bytes; its inner
                        # reference must also point to this scene's original photo.
                        data = path.read_bytes()
                        if hashlib.sha256(data).hexdigest() != item["sourceSHA256"]:
                            raise ValueError("深度修正在查找期间已经改变")
                        if json.loads(data)["sourceIdentity"]["heicSHA256"] != item["photoSHA256"]:
                            raise ValueError("深度修正不属于此场景的原照片")
                    result["resources"][kind] = str(path)
                except (OSError, ValueError, KeyError, TypeError) as error:
                    result["skippedResources"][kind] = str(error)
        return {"import_result": result}

    def prepare_poses(self, batch):
        receipt = {"transaction": batch["transaction"]}
        live_faces, anchor_pivots = [], {}
        try:
            authored, rest = [], set()
            for item in batch["poses"]:
                if item.get("anchorOnly"):
                    continue
                pose = item["portablePose"]
                if (pose.get("version") == 1 and pose.get("jointLocalRotation") == {}
                        and pose.get("meshExpressions") is None and "hipsTranslationM" not in pose
                        and pose["modelSHA256"] == item["sourceSHA256"]):
                    rest.add(item["id"])
                else:
                    authored.append(item)
            with (pose_previews(batch["actors"], authored) if authored else nullcontext({})) as samples:
                prepared = {}
                for item in batch["poses"]:
                    key = item["id"]
                    path = Path(item["asset"])
                    identity = item.get("sourceSHA256")
                    if item.get("anchorOnly"):
                        fingerprint = self.asset_identity(path)
                        if fingerprint != identity:
                            raise ValueError("锚点所对应的原人物已变化，未应用。")
                        instance = self.prepared.get(key) or self.instances.get(key)
                        if instance is None or instance.path != path or instance.source_sha256 != fingerprint:
                            instance = self.load_instance(path, fingerprint=fingerprint)
                        anchor_pivots[key] = instance.proxy["pivot"]
                        continue
                    pose = item["portablePose"]
                    # Authored samples are checked by the Swift companion.
                    # A neutral snapshot has no generated mesh to apply;
                    # load the verified author's rest rig directly.
                    live = None
                    if not pose["jointLocalRotation"] and "hipsTranslationM" not in pose:
                        instance = self.load_instance(path, identity)
                        weights = pose.get("meshExpressions") or {}
                        if key in rest or (instance.avatar and weights.keys() <= instance.avatar.expressions.keys()):
                            live = instance
                            live_faces.append(key)
                    prepared[key] = live or self.load_instance(path, identity, pose=pose, sample=samples[key])
                    if "restoredActorAnchor" in item:
                        # Both rendered paths report the same original VRM pivot.
                        anchor_pivots[key] = prepared[key].proxy["pivot"]
        except (OSError, ValueError, RuntimeError, KeyError, IndexError) as error:
            return {"import_result": {**receipt, "poseError": str(error)}}
        self.prepared.update(prepared)
        return {"import_result": {**receipt, "posed": [item["id"] for item in batch["poses"]], "liveFaces": live_faces,
                                  "poseAnchorPivots": anchor_pivots}}

    def display_meshes(self, requested, only=None):
        only = None if only is None else set(only)
        for key, item in self.instances.items():
            paths = tuple(requested.get(item.source_sha256, ())) if only is None or key in only else ()
            if paths == item.display_lod:
                continue
            if paths and paths not in self.loaded_lod:
                low = []
                for path in paths:
                    if path:
                        reader = vtkXMLPolyDataReader()
                        reader.SetFileName(path)
                        reader.Update()
                        low.append(reader.GetOutput())
                    else:
                        low.append(None)
                self.loaded_lod[paths] = low
            low = self.loaded_lod.get(paths, [])
            for index, (actor, original) in enumerate(item.original_parts):
                mapper = original
                if index < len(low) and (proxy := low[index]) is not None and proxy.GetNumberOfPolys():
                    key = paths[index], index
                    mapper = item.lod_mappers.get(key)
                    if mapper is None:
                        # Switching a mapper keeps its existing VBO live, unlike
                        # replacing the original mapper input at each gesture.
                        mapper = original.NewInstance()
                        mapper.ShallowCopy(original)
                        mapper.SetInputData(proxy)
                        item.lod_mappers[key] = mapper
                actor.SetMapper(mapper)
            item.display_lod = paths

    def apply_lights(self, requested, studio):
        if studio != self.studio_enabled:
            for light in self.studio_lights:
                light.SetSwitch(studio)
            self.studio_enabled = studio
        desired = {light["id"] for light in requested}
        for key in self.user_lights.keys() - desired:
            self.renderer.RemoveLight(self.user_lights.pop(key))
        for record in requested:
            key = record["id"]
            if key not in self.user_lights:
                light = vtkLight()
                light.SetLightTypeToSceneLight()
                light.SetConeAngle(180)
                light.SetAttenuationValues(1, 0, 1)
                self.renderer.AddLight(light)
                self.user_lights[key] = light
            light = self.user_lights[key]
            light.SetSwitch(record["enabled"])
            light.SetIntensity(record["intensity"])
            light.SetColor(*record["rgb"])
            angles = record.get("directionAngles")
            light.SetPositional(angles is None)
            light.SetPosition(*(record["positionM"] if angles is None else view_basis(angles)[0]))

    def matches_model(self, current, requested, verify):
        expected = requested.get("sourceSHA256")
        if (current.path != Path(requested["asset"]) or current.portable_pose != requested.get("portablePose")
                or (expected and current.source_sha256 != expected)):
            return False
        if not verify:
            return True
        try:
            return self.asset_identity(current.path) == current.source_sha256
        except (OSError, ValueError):
            return False

    def resample_motion(self, records):
        """Keep this preview worker's actor materials and source topology."""
        from stage_portable import check_self_contained

        updated = []
        for record in records:
            instance = self.instances.get(record["id"])
            pose = record.get("portablePose")
            if (instance is None or instance.portable_pose is None or not pose or instance.portable_pose == pose
                    or str(instance.path) != record["asset"]
                    or instance.source_sha256 != record.get("sourceSHA256")):
                continue
            try:
                if self.asset_identity(instance.path) != instance.source_sha256:
                    continue
                key = instance.path, instance.source_sha256
                if key not in self.motion_sources:
                    self.motion_sources[key] = False
                    check_self_contained(instance.path)
                    self.motion_sources[key] = True
            except (OSError, ValueError, RuntimeError):
                continue
            if self.motion_sources[key]:
                updated.append(record)

        if not updated:
            return
        actors = [{"id": entry["id"], "source": entry["asset"]} for entry in updated]
        try:
            # One validated Swift sampling batch for the displayed cast.
            # The existing normal load path still handles unsupported/bad samples.
            with pose_previews(actors, updated) as samples:
                for entry in updated:
                    key = entry["id"]
                    instance = self.instances[key]
                    parts = [actor for actor, _ in instance.original_parts]
                    apply_sample(parts, instance.path, samples[key])
                    bounds = [actor.GetBounds() for actor in parts]
                    instance.proxy["bounds"] = tuple((min if edge % 2 == 0 else max)(b[edge] for b in bounds)
                                                      for edge in range(6))
                    instance.portable_pose = entry["portablePose"]
        except (OSError, ValueError, RuntimeError, IndexError):
            pass

    def has_translucent_subjects(self):
        return any(part.HasTranslucentPolygonalGeometry()
                   for instance in self.instances.values() for part in instance.group.GetParts())

    def frame(self, command):
        self.apply_lights(command.get("lights", []), command.get("studioLights", True))
        self.environment_error = self.environment.apply(command.get("environmentLight"), self.asset_identity)
        if self.environment_error and any(key in command for key in ("exportObjectsPNG", "capturePhotoActor", "capturePSD")):
            raise ValueError(f"环境光不可用：{self.environment_error}。请重联，或关闭后再出片。")
        objects, selection = command["objects"], command.get("selection")
        if command.get("motionPreview"):
            self.resample_motion(objects)
        desired = {item["id"]: item for item in objects}
        scope = command.get("visibleObjectIds")
        visible = None if scope is None else set(scope)
        apply_visibility = visible is not None or self.local_visibility_active
        self.local_visibility_active = visible is not None
        topology_changed = False
        verify_sources = command.get("verifyModelSources", False)
        remember_removal = command.get("rememberSingleRemoval") and not verify_sources
        if verify_sources:
            self.recently_removed = None
        removed = None
        if remember_removal and len(missing := self.instances.keys() - desired.keys()) == 1:
            key = next(iter(missing))
            if (instance := self.instances[key]).reusable_mesh:
                # Only a single recent self-contained static object. No
                # additional mesh/texture copy, or cache attached to history.
                removed = (key, instance)
        for key in list(self.instances):
            old = self.instances[key]
            if key not in desired or not self.matches_model(old, desired[key], verify_sources):
                self.renderer.RemoveActor(old.group)
                del self.instances[key]
                topology_changed = True
        rows = {}
        for item in objects:
            key, path = item["id"], Path(item["asset"])
            if key not in self.instances:
                try:
                    preloaded = self.prepared.pop(key, None)
                    recent = self.recently_removed if remember_removal else None
                    if recent and recent[0] == key:
                        self.recently_removed = None
                        if self.matches_model(recent[1], item, verify=True):
                            preloaded = recent[1]
                    instance = (preloaded if preloaded and self.matches_model(preloaded, item, verify_sources)
                                else self.load_instance(path, item.get("sourceSHA256"), pose=item.get("portablePose")))
                    instance.group.SetVisibility(visible is None or key in visible)
                    self.instances[key] = instance
                    self.renderer.AddActor(instance.group)
                    topology_changed = True
                except (OSError, ValueError, RuntimeError, IndexError) as error:
                    rows[key] = {"error": str(error)}
                    continue
            instance = self.instances[key]
            if apply_visibility:
                instance.group.SetVisibility(visible is None or key in visible)
            instance.group.SetPosition(item["translationM"])
            instance.group.SetOrientation(item["rotationDegrees"])
            instance.group.SetScale(*(item.get("uniformScale", 1.0),) * 3)
            instance.apply_materials(item.get("materialOverrides", {}))
            rows[key] = {"materials": instance.materials, "proxy": instance.proxy, "sourceSHA256": instance.source_sha256}
            if instance.avatar is not None:
                instance.avatar.apply(item.get("expressionWeights", {}))
            if instance.expression_names:
                rows[key]["expressions"] = instance.expression_names
            if instance.mouth:
                axis = instance.group.GetMatrix().MultiplyPoint((*instance.mouth[2], 0.0))[:3]
                length = math.hypot(*axis)
                rows[key]["mouth"] = {"position_m": point_in_stage(instance.group, instance.mouth[0]),
                                      "inward": [x / length for x in axis]}
        if not command.get("retainPreparedImports"):
            self.prepared.clear()
        if remember_removal and topology_changed:
            self.recently_removed = removed  # The next editor topology change supersedes this entry.
        if topology_changed and self.preview is not None:
            # Previous raster caches can have the same key for pre-identity
            # documents that used these paths before the files were replaced.
            self.rigid_drag.reset()
            self.stationary_seed.clear()
            self.selection_raster.key = None

        export_ids = command.get("exportObjectsPNG")
        capture_folder = command.get("capturePSD")
        photo = command.get("capturePhotoActor")
        exporting = export_ids is not None or capture_folder is not None or photo is not None
        requested = {} if exporting else command.get("previewMeshes", {})
        self.highlight.SetVisibility(False)
        for actor in self.mouth_actors:
            actor.SetVisibility(False)
        camera = dict(command["camera"])
        if camera.get("focusM") is None or camera.get("fitSpanM") is None:
            self.display_meshes({})  # Fit always uses the original surfaces.
            if any(instance.group.GetVisibility() for instance in self.instances.values()):
                bounds = self.renderer.ComputeVisiblePropBounds()
                camera["focusM"], camera["fitSpanM"] = fit_scene_bounds(
                    camera, bounds, *command.get("aspect", command["view"]))
            else:
                camera["focusM"], camera["fitSpanM"] = [0, 0, 0], 1
        self.display_meshes(requested, command.get("previewMeshActors"))
        focus = camera["focusM"]
        section = command.get("section")
        selected = self.instances.get(selection)
        if selected and not selected.group.GetVisibility():
            selected = None
        if selected and not (section == "mouth" and selected.mouth):
            bounds = (bounds_in_stage(selected.group, selected.proxy["parts"][section])
                      if section in selected.parts else selected.group.GetBounds())
            self.outline.SetBounds(bounds)
            self.highlight.SetVisibility(True)

        width, height = command["view"]
        if exporting:
            if self.rigid_drag is not None:
                self.rigid_drag.reset()
            self.window.MakeCurrent()
            device_edge = vtkTextureObject.GetMaximumTextureSize(self.window)
            if device_edge > 0 and max(width, height) > device_edge:
                raise ValueError(f"输出画幅超过当前 EGL 设备的单边能力（{device_edge} 像素）。")
        self.window.SetSize(width, height)
        offset, right, up = film_basis(camera)
        fitted = self.renderer.GetActiveCamera()
        fitted.SetViewUp(*(up if camera.get("rollDegrees") or abs(camera["angles"][1]) == 90 else (0, 1, 0)))
        fitted.SetFocalPoint(focus)
        fitted.SetPosition(tuple(a + depth_at(camera) * b for a, b in zip(focus, offset)))
        aspect = command.get("aspect", (width, height))
        scale = vertical_half_span(camera, *aspect)
        angle = lens_angle(camera, *aspect)
        if angle is None:
            fitted.ParallelProjectionOn()
            fitted.SetParallelScale(scale)
        else:
            fitted.ParallelProjectionOff()
            fitted.UseHorizontalViewAngleOn()
            fitted.SetViewAngle(angle)
        if selected and section == "mouth" and selected.mouth:
            mouth = rows[selection]["mouth"]
            pos, axis = mouth["position_m"], mouth["inward"]
            self.mouth_dot.SetCenter(pos)
            self.mouth_dot.SetRadius(9 * scale / height)
            self.mouth_line.SetPoint1(pos)
            self.mouth_line.SetPoint2(tuple(a + b * scale * 0.20 for a, b in zip(pos, axis)))
            for actor in self.mouth_actors:
                actor.SetVisibility(True)
        transparent = command.get("transparentPreview")
        selection_preview = (self.preview is not None and not exporting and visible is None
                             and not (command.get("pickAt") or command.get("pickSurfaces") or
                                      command.get("compositionPreview") or command.get("movingRigid") or
                                      command.get("movingRigidIds"))
                             and section is None and self.instances and len(self.instances) == len(desired))
        if selection_preview and transparent:
            selection_preview = not self.has_translucent_subjects()
        # The outline derives from the object's bounds, but its separate float
        # line mesh can round the bounds differently. Only the scene should
        # determine its clipping when reusing the unchanged photographic layer.
        exclude_outline = selection_preview and transparent and self.highlight.GetVisibility()
        if exclude_outline:
            self.highlight.VisibilityOff()
        if export_ids is not None and (clip := command.get("isolatedPNGClip")):
            fitted.SetClippingRange(*clip)
        else:
            self.renderer.ResetCameraClippingRange()
        if exclude_outline:
            self.highlight.VisibilityOn()
        if self.stationary_seed is not None and (exporting or command.get("pickAt") or command.get("pickSurfaces")):
            self.stationary_seed.clear()
        if "pickSurfaces" in command:
            return {"surfaces": self.pick_surfaces(command["pickSurfaces"], width, height)}
        if click := command.get("pickAt"):
            if command.get("pickStack"):
                return self.pick_stack(*click, height)
            if command.get("pickSurface"):
                return self.pick_surface(*click, height)
            return {"pickedObject": self.pick_object(*click, height)}
        if photo is not None:
            from stage_photo_capture import capture_photo_actor
            capture_photo_actor(self, photo["ids"] if "ids" in photo else photo["id"],
                                Path(photo["folder"]), width, height,
                                preview_calibration=photo.get("previewCalibration"),
                                foreground_range=photo.get("foregroundRange", False))
            return {"photoCapture": True, "projectionCamera": camera}
        if capture_folder is not None:
            from stage_psd_capture import capture_psd

            requested_ids = command.get("psdObjectIds")
            scope = desired if requested_ids is None else {key: desired[key] for key in requested_ids}
            preserve_scene = command.get("preservePSDSceneOcclusion", False)
            if preserve_scene and (missing := set(desired).difference(self.instances)):
                source = Path(desired[next(iter(missing))]["asset"]).name
                raise ValueError(f"无法核对 {source} 的场景遮挡；可先重联，或使用隔离导出。")
            ordered = []
            scene_labels = command.get("psdLayerNames", {})
            names = {key: scene_labels.get(key) or Path(item["asset"]).stem for key, item in scope.items()}
            occupied_names = set(names.values())
            next_number = {}
            for key, item in scope.items():
                source = Path(item["asset"]).name
                if key not in self.instances:
                    raise ValueError(f"无法导出 {source}：{rows[key]['error']}。")
                stem = names[key]
                number = next_number.get(stem, 1)
                name = stem
                if number > 1:
                    # A generated suffix must not take a different object's literal name.
                    while (name := f"{stem} ({number})") in occupied_names:
                        number += 1
                    occupied_names.add(name)
                next_number[stem] = number + 1
                ordered.append({"id": key, "name": name})
            optical = None
            if command.get("sceneOptics") and not fitted.GetParallelProjection():
                from stage_focus_capture import capture_focus
                optical = lambda: capture_focus(self, camera, command["sceneOptics"], right, up,
                                                width, height, rgba_pixels=True)
            capture_psd(self, Path(capture_folder), ordered, width, height,
                        trim=command.get("trimPSD", False), optics=optical,
                        registered=command.get("photoRegisteredPSD", False), preserve_scene=preserve_scene,
                        selected_export=requested_ids is not None, metric_depth=command.get("metricPSDDepth", False))
            return {"psdCapture": True}
        if export_ids is not None:
            optical = None
            if command.get("sceneOptics") and not fitted.GetParallelProjection():
                from stage_focus_capture import capture_focus
                optical = lambda: capture_focus(self, camera, command["sceneOptics"], right, up, width, height)
            result = {"object_png": self.isolated_png(set(export_ids), rows, desired, optical,
                                    preserve_scene=command.get("preserveSceneOcclusion", False))}
            if command.get("includeStageBackground"):
                result["stageBackgroundRGB"] = self.renderer.GetBackground()
            return result
        options = command.get("focusGuide")
        if command.get("compositionPreview") and self.preview is not None:
            if options and not fitted.GetParallelProjection():
                from stage_focus_guide import focus_guide_frame
                raster, guide = focus_guide_frame(self, width, height, options,
                                                  capture_color=lambda: self.preview.publish(self, True))
                return {"frame_shared": raster, "focusGuide": guide, "camera": camera, "rows": rows}
            return {"frame_shared": self.shared_raster(True), "camera": camera, "rows": rows}
        if self.preview is not None:
            selection_mode = (selection, bool(transparent))
            prepare_selection = topology_changed or selection_mode != self.last_preview_selection
            self.last_preview_selection = selection_mode
            # Cache only the geometry that is actually visible in this
            # raster. The renderer still owns hidden objects and inspector
            # rows, but neither belongs to its retained light and depth.
            scene, raster = self.instances, command
            if visible is not None:
                scene = {key: item for key, item in scene.items() if key in visible}
                raster = {**command, "objects": [item for item in objects if item["id"] in visible]}
            with self.edit_shading(command.get("editorSimpleShading"), scene):
                partial = self.rigid_drag.preview(raster, camera, scene)
                if partial is None:
                    self.rigid_drag.full_rendered()
                    # When every visible object is moving, there is no
                    # stationary layer to restore. Preserve the full draw and
                    # bypass only its redundant image assembly on opaque edits.
                    group = raster.get("movingRigidIds")
                    direct_rgba = not transparent and section is None and bool(group) and scene.keys() == set(group)
                    draw = lambda: self.shared_raster(transparent, direct_rgba=direct_rgba)
                    if selection_preview:
                        # Qt composites the photograph separately. Match the foreground's
                        # render mode as well as the actual scene and camera.
                        key = (objects, camera, command["view"], command.get("aspect"), command.get("lights"), self.studio_enabled,
                               command.get("editorSimpleShading", False),
                               command.get("environmentLight") if not self.environment_error else None,
                               tuple((i, m.display_lod) for i, m in self.instances.items()), fitted.GetClippingRange(),
                               bool(transparent))
                        prime = prepare_selection and (transparent or not self.has_translucent_subjects())
                        image = self.selection_raster.draw(key, (width, height), prime, draw)
                    else:
                        image = draw()
                    self.stationary_seed.remember(raster, camera, scene)
                    return {"frame_shared": image, "camera": camera, "rows": rows,
                            "clipRange": fitted.GetClippingRange()}
                self.stationary_seed.clear()
                preview, dirty = partial
                return {"frame_shared": preview, "previewDirty": dirty, "camera": camera, "rows": rows}
        if options and not fitted.GetParallelProjection() and transparent:
            from stage_focus_guide import focus_guide_frame
            raster, guide = focus_guide_frame(self, width, height, options)
            return {"frame_png": raster, "focusGuide": guide, "camera": camera, "rows": rows}
        raster = self.transparent_raster() if transparent else self.raster()
        return {"frame_png": raster, "camera": camera, "rows": rows}

    @contextmanager
    def without_selection_overlays(self):
        highlight = self.highlight.GetVisibility()
        overlays = [(layer, layer.GetDraw()) for layer in self.window.GetRenderers() if layer != self.renderer]
        try:
            self.highlight.VisibilityOff()
            for layer, _ in overlays:
                layer.DrawOff()
            yield
        finally:
            self.highlight.SetVisibility(highlight)
            for layer, drawn in overlays:
                layer.SetDraw(drawn)

    def surface_selector(self):
        from vtkmodules.vtkCommonDataModel import vtkDataObject
        from vtkmodules.vtkRenderingOpenGL2 import vtkOpenGLHardwareSelector

        selector = vtkOpenGLHardwareSelector()
        selector.SetRenderer(self.renderer)
        selector.SetFieldAssociation(vtkDataObject.FIELD_ASSOCIATION_CELLS)
        selector.SetActorPassOnly(True)
        return selector

    def pick_surface(self, x, y, height):
        from vtkmodules.vtkCommonDataModel import vtkSelectionNode

        y = height - 1 - y
        selector = self.surface_selector()
        selector.SetCaptureZValues(True)
        selector.SetArea(x, y, x, y)
        with self.without_selection_overlays():
            selection = selector.Select()
        hit = selection.GetNode(0) if selection is not None else None
        if hit is None:
            return {"pickedObject": None}
        properties = hit.GetProperties()
        return self.surface_sample(properties.Get(vtkSelectionNode.PROP()),
                                   properties.Get(vtkSelectionNode.ZBUFFER_VALUE()), x, y)

    def pick_surfaces(self, points, width, height):
        # Render the actual opaque subject ownership and Z on one camera
        # pass. Single clicks and unsupported blends retain the exact
        # original selector; they do not incur a wider bulk readback.
        if (len(points) > 1 and not self.has_translucent_subjects()
                and all(0 <= x < width and 0 <= y < height for x, y in points)):
            result = self.surface_batch([(x, height - 1 - y) for x, y in points])
            if result is not None:
                return result
        return [self.pick_surface(x, y, height) for x, y in points]

    def surface_batch(self, points):
        from vtkmodules.vtkCommonCore import vtkFloatArray
        from vtkmodules.vtkIOImage import vtkImageImport

        xs, ys = zip(*points)
        left, bottom, right, top = min(xs), min(ys), max(xs), max(ys)
        width, height = right - left + 1, top - bottom + 1
        selector, depth = self.surface_selector(), vtkFloatArray()
        selector.SetArea(left, bottom, right, top)
        with self.without_selection_overlays():
            try:
                if not selector.CaptureBuffers():
                    return None
                native = selector.GetRawPixelBuffer(selector.ACTOR_PASS)
                if native is None or not self.window.GetZbufferData(left, bottom, right, top, depth):
                    return None
                reader = vtkImageImport()
                reader.SetDataScalarTypeToUnsignedChar()
                reader.SetNumberOfScalarComponents(3)
                reader.SetDataExtent(0, width - 1, 0, height - 1, 0, 0)
                reader.SetWholeExtent(reader.GetDataExtent())
                reader.SetImportVoidPointer(native, 1)
                reader.Update()
                color = reader.GetOutput().GetPointData().GetScalars()
                samples = []
                for x, y in points:
                    offset = (y - bottom) * width + x - left
                    r, g, b = map(int, color.GetTuple3(offset))
                    owner = r | (g << 8) | (b << 16)  # Native hardware ACTOR_PASS, ID + 1.
                    distance = depth.GetValue(offset)
                    if owner and not 0 <= distance < 1:
                        return None
                    prop = selector.GetPropFromID(owner - 1) if owner else None
                    samples.append(self.surface_sample(prop, distance, x, y))
                return samples
            finally:
                selector.ClearBuffers()

    def surface_sample(self, prop, depth, x, y):
        from vtkmodules.vtkCommonMath import vtkMatrix4x4

        key = next((key for key, item in self.instances.items() if item.group == prop), None)
        if key is None or not (0 <= depth < 1):
            return {"pickedObject": None}
        # Both native pick paths use the same true pixel-center coordinates.
        self.renderer.SetDisplayPoint(x + .5, y + .5, depth)
        self.renderer.DisplayToWorld()
        point = self.renderer.GetWorldPoint()
        camera = self.renderer.GetActiveCamera()
        axial_m = sum((p / point[3] - c) * d for p, c, d in zip(
            point, camera.GetPosition(), camera.GetDirectionOfProjection()))
        inverse = vtkMatrix4x4()
        vtkMatrix4x4.Invert(prop.GetMatrix(), inverse)
        a, b, c, w = inverse.MultiplyPoint(point)
        return {"pickedObject": key, "pickedSurface": [a / w, b / w, c / w], "pickedCameraDepthM": axial_m,
                "pickedWorldM": [coordinate / point[3] for coordinate in point[:3]]}

    def pick_object(self, x, y, height):
        y = height - 1 - y
        pickable = vtkPropCollection()
        for instance in self.instances.values():
            if instance.group.GetVisibility() and can_cover_pick(self.renderer, instance.group, x, y):
                pickable.AddItem(instance.group)
        if not pickable.GetNumberOfItems():
            return None
        picker = vtkPropPicker()
        # Ask this same renderer for the nearest rendered scene prop. Do
        # not let the selection outline or separate mouth marker intercept it.
        if not picker.PickProp(x, y, self.renderer, pickable):
            return None
        selected = picker.GetPath().GetFirstNode().GetViewProp()
        return next((key for key, instance in self.instances.items()
                     if instance.group == selected), None)

    def pick_stack(self, x, y, height):
        from vtkmodules.vtkRenderingCore import vtkCellPicker

        y = height - 1 - y
        picker = vtkCellPicker()
        picker.PickFromListOn()
        picker.SetTolerance(0)
        camera = self.renderer.GetActiveCamera()
        origin, direction = camera.GetPosition(), camera.GetDirectionOfProjection()
        hits = []
        # Intersect each visible original group with the same pixel-center
        # ray, independently of the geometry in front. No repeated GPU
        # selection passes, and no change to the actors' visibility.
        for key, obj in self.instances.items():
            group = obj.group
            if not (group.GetVisibility() and can_cover_pick(self.renderer, group, x, y)):
                continue
            picker.InitializePickList()
            picker.AddPickList(group)
            if picker.Pick(x + .5, y + .5, 0, self.renderer) and picker.GetCellId() >= 0:
                world = picker.GetPickPosition()
                depth = sum((p - a) * axis for p, a, axis in zip(world, origin, direction))
                hits.append((depth, key, world))
        hits.sort(key=lambda hit: hit[0])
        if not hits:
            return {"pickedObject": None, "pickedStack": []}
        return {"pickedObject": hits[0][1], "pickedWorldM": hits[0][2],
                "pickedStack": [key for _, key, _ in hits]}

    @contextmanager
    def edit_shading(self, enabled, scene):
        if not enabled:
            yield
            return
        # This is an editor display choice. Do not change authored lights,
        # persist material overrides, or leave them modified for later jobs.
        renderer = self.renderer
        lights = tuple(renderer.GetLights())
        environment = renderer.GetUseImageBasedLighting()
        if not hasattr(self, "edit_headlight"):
            self.edit_headlight = vtkLight()
            self.edit_headlight.SetLightTypeToHeadlight()
            self.edit_headlight.SetIntensity(0.9)
        simpler = []
        try:
            renderer.RemoveAllLights()
            renderer.AddLight(self.edit_headlight)
            if environment:
                renderer.UseImageBasedLightingOff()
            for item in scene.values():
                if item.avatar is not None:
                    continue
                for actor, _ in item.original_parts:
                    prop = actor.GetProperty()
                    if (prop.GetInterpolation() == VTK_PBR and not prop.GetNumberOfTextures()
                            and actor.GetTexture() is None and not actor.HasTranslucentPolygonalGeometry()):
                        simpler.append(prop)
                        prop.SetInterpolationToGouraud()
            yield
        finally:
            for prop in simpler:
                prop.SetInterpolationToPBR()
            if environment:
                renderer.UseImageBasedLightingOn()
            renderer.RemoveLight(self.edit_headlight)
            for light in lights:
                renderer.AddLight(light)

    def shared_raster(self, transparent, *, direct_rgba=False):
        overlay = self.mouth_overlay
        original = overlay.GetPreserveDepthBuffer()
        # The normally empty mouth overlay would erase the last real geometry
        # depth even though it adds nothing. Keep it for the next placement.
        if not any(actor.GetVisibility() for actor in self.mouth_actors):
            overlay.PreserveDepthBufferOn()
        try:
            if transparent:
                return self.transparent_raster(lambda: self.preview.publish(self, True))
            self.image.SetInputBufferTypeToRGBA()
            return self.preview.publish(self, False, direct_rgba=direct_rgba)
        finally:
            overlay.SetPreserveDepthBuffer(original)
            self.image.SetInputBufferTypeToRGB()

    def isolated_png(self, object_ids, rows, desired, optical=None, *, preserve_scene=False):
        for missing in object_ids.difference(self.instances):
            source = Path(desired.get(missing, {}).get("asset", "物体")).name
            reason = rows.get(missing, {}).get("error", "物体已不在场景")
            raise ValueError(f"无法导出 {source}：{reason}。")
        if preserve_scene and (unavailable := next((key for key in desired if key not in self.instances), None)):
            # The editor may still show a previously loaded occluder. The
            # independent export must not treat a missing visible source as empty.
            source = Path(desired[unavailable]["asset"]).name
            raise ValueError(f"无法核对 {source} 的场景遮挡；可先重联，或使用隔离导出。")
        # Fit and clip the complete scene first; selected actors retain their
        # projection and depth order. Nothing else is drawn into this PNG.
        other_groups = [instance.group for key, instance in self.instances.items() if key not in object_ids]
        groups = [instance.group for key, instance in self.instances.items() if key in object_ids]
        actors = [self.highlight, *self.mouth_actors]
        if not preserve_scene:
            actors.extend(other_groups)
        visibility = [actor.GetVisibility() for actor in actors]
        try:
            for actor in actors:
                actor.SetVisibility(False)
            if preserve_scene:
                def placement(key):
                    item = desired[key]
                    return (self.instances[key].source_sha256, *item["translationM"], *item["rotationDegrees"],
                            item.get("uniformScale", 1.0))

                selected_placements = {placement(key) for key in object_ids}
                coincident = [instance.group for key, instance in self.instances.items()
                              if key not in object_ids and placement(key) in selected_placements]
                return visible_selection_png(self, groups, other_groups, coincident)
            if optical is not None:
                return optical()
            return still_opaque_occlusion(self, groups)
        finally:
            for actor, visible in zip(actors, visibility):
                actor.SetVisibility(visible)

    def transparent_raster(self, readback=None):
        background, alpha = self.renderer.GetBackground(), self.renderer.GetBackgroundAlpha()
        try:
            self.renderer.SetBackground(0, 0, 0)
            self.renderer.SetBackgroundAlpha(0)
            self.image.SetInputBufferTypeToRGBA()
            return (readback or self.raster)()
        finally:
            self.image.SetInputBufferTypeToRGB()
            self.renderer.SetBackground(*background)
            self.renderer.SetBackgroundAlpha(alpha)


def main():
    viewport = StageSurface(PreviewReadback(sys.argv[1]) if len(sys.argv) > 1 else None)
    emit(ready=True)
    for line in sys.stdin:
        try:
            command = json.loads(line)
            result = viewport.prepare_import(command["import"]) if "import" in command else viewport.frame(command)
            if viewport.environment_error and ("frame_shared" in result or "frame_png" in result):
                result["environmentError"] = viewport.environment_error
            emit(**result)
        except (KeyError, TypeError, ValueError, OSError, RuntimeError) as error:
            emit(error=str(error))


if __name__ == "__main__":
    main()
