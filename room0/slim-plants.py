"""Run by fetch-assets.py inside Blender: `-- <name> <share of leaves to keep>`.
A scanned tree has millions of triangles. This keeps some of its leaves, makes those bigger so it stays as
full, thins the wood, and writes one model whose materials Godot fills in (room0/outdoors.gd)."""
import bmesh, bpy, math, os, random, sys
import numpy as np

name, keep = sys.argv[-2], float(sys.argv[-1])
here = os.path.dirname(os.path.realpath(__file__))
bpy.ops.object.select_all(action="SELECT")
bpy.ops.object.delete()
bpy.ops.import_scene.gltf(filepath=f"{here}/.plants/{name}/{name}.gltf")
cut = {f[:-10] for f in os.listdir(f"{here}/.plants/{name}/textures") if f.endswith("_alpha.png")}
random.seed(1)


def is_leaf(mat):
    return mat.name.split(".")[0] in cut or any(mat.name.split(".")[0].endswith(c[len(name):]) and c != name for c in cut)


for o in [o for o in bpy.data.objects if o.type == "MESH"]:
    bpy.context.view_layer.objects.active = o
    bpy.ops.object.select_all(action="DESELECT")
    o.select_set(True)
    if len(o.data.materials) > 1:
        bpy.ops.object.mode_set(mode="EDIT")
        bpy.ops.mesh.separate(type="MATERIAL")
        bpy.ops.object.mode_set(mode="OBJECT")
before = after = 0
for o in [o for o in bpy.data.objects if o.type == "MESH"]:
    me = o.data
    before += len(me.polygons)
    if keep < 1.0 and is_leaf(me.materials[0]):
        n = len(me.vertices)
        edges = np.empty(len(me.edges) * 2, np.int32)
        me.edges.foreach_get("vertices", edges)
        edges = edges.reshape(-1, 2)
        # glTF splits vertices at seams, so weld by position first: a leaf is what hangs together
        co = np.empty(n * 3, np.float32)
        me.vertices.foreach_get("co", co)
        co = co.reshape(-1, 3)
        _, weld = np.unique(np.round(co, 5), axis=0, return_inverse=True)
        weld = weld.reshape(-1)
        label = np.arange(weld.max() + 1)
        a, b = weld[edges[:, 0]], weld[edges[:, 1]]
        while True:
            low = np.minimum(label[a], label[b])
            new = label.copy()
            np.minimum.at(new, a, low)
            np.minimum.at(new, b, low)
            new = new[new]
            if (new == label).all():
                break
            label = new
        _, leaf = np.unique(label[weld], return_inverse=True)
        count = np.bincount(leaf)
        middle = np.stack([np.bincount(leaf, co[:, i]) for i in range(3)], 1) / count[:, None]
        stay = np.random.default_rng(1).random(len(count)) < keep
        grow = min(keep ** -0.5, 2.6)
        # leaves grow from where they are fixed; the middle is close enough
        co = (middle[leaf] + (co - middle[leaf]) * grow).astype(np.float32)
        me.vertices.foreach_set("co", co.reshape(-1))
        bm = bmesh.new()
        bm.from_mesh(me)
        bm.verts.ensure_lookup_table()
        bmesh.ops.delete(bm, geom=[bm.verts[i] for i in np.nonzero(~stay[leaf])[0]], context="VERTS")
        bm.to_mesh(me)
        bm.free()
        print("leaves", len(count), "kept", int(stay.sum()))
    elif len(me.polygons) > 25000:
        m = o.modifiers.new("thin", "DECIMATE")
        m.ratio = 25000 / len(me.polygons)
        bpy.context.view_layer.objects.active = o
        bpy.ops.object.modifier_apply(modifier="thin")
    after += len(o.data.polygons)
os.makedirs(f"{here}/plants/{name}", exist_ok=True)
bpy.ops.export_scene.gltf(filepath=f"{here}/plants/{name}/{name}.glb", export_format="GLB", export_yup=True, export_tangents=True, export_animations=False, export_image_format="NONE")
print("ROOM0", name, before, "->", after, [m.name for m in bpy.data.materials], "leaves:", cut)
