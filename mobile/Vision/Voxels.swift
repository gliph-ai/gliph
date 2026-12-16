//  A person's voxel character, drawn.
//
//  The cubes come from the core (core/src/avatar.rs), the same for every
//  client. This file only turns them into something to look at: a RealityKit
//  entity for the volume, and a flat face for a list row.

import RealityKit
import SwiftUI

struct VoxelModel: Decodable {
    var w = 12
    var h = 22
    var d = 8
    var head_y = 11
    /// `[x, y, z, 0xRRGGBB]`
    var voxels: [[Int]] = []

    private static var cache: [String: VoxelModel] = [:]

    @MainActor
    static func of(_ store: Store, seed: String, look: String = "", kind: String) -> VoxelModel {
        let key = kind + ":" + seed + ":" + look
        if let m = cache[key] { return m }
        let m = (store.avatar(seed: seed, look: look, kind: kind).data(using: .utf8))
            .flatMap { try? JSONDecoder().decode(VoxelModel.self, from: $0) } ?? VoxelModel()
        cache[key] = m
        return m
    }
}

private func rgb(_ c: Int) -> (Double, Double, Double) {
    (Double((c >> 16) & 0xff) / 255, Double((c >> 8) & 0xff) / 255, Double(c & 0xff) / 255)
}

extension VoxelModel {
    /// The six faces of a unit cube: the neighbour that hides it, then its
    /// corners, counter-clockwise from outside.
    private static let faces: [(SIMD3<Int>, [SIMD3<Float>])] = [
        ([1, 0, 0], [[1, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 1]]),
        ([-1, 0, 0], [[0, 0, 0], [0, 0, 1], [0, 1, 1], [0, 1, 0]]),
        ([0, 1, 0], [[0, 1, 0], [0, 1, 1], [1, 1, 1], [1, 1, 0]]),
        ([0, -1, 0], [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]]),
        ([0, 0, 1], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]),
        ([0, 0, -1], [[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]]),
    ]

    /// The whole character, `height` metres tall, standing on y = 0 and
    /// centred on the other two axes. One mesh per colour, outside faces only:
    /// a cube per voxel would be six hundred entities for one person.
    @MainActor
    func entity(height: Float) -> Entity {
        let s = height / Float(h)
        var filled = Set<SIMD3<Int>>()
        for v in voxels where v.count == 4 { filled.insert([v[0], v[1], v[2]]) }
        var byColour: [Int: (p: [SIMD3<Float>], n: [SIMD3<Float>], i: [UInt32])] = [:]
        for v in voxels where v.count == 4 {
            let at = SIMD3<Int>(v[0], v[1], v[2])
            let origin = SIMD3<Float>(Float(v[0]) - Float(w) / 2, Float(v[1]), Float(v[2]) - Float(d) / 2)
            for (dir, corners) in Self.faces where !filled.contains(at &+ dir) {
                // Taken out while it grows: left in the dictionary, every
                // append would copy the arrays.
                var m = byColour.removeValue(forKey: v[3]) ?? ([], [], [])
                let base = UInt32(m.p.count)
                for c in corners {
                    m.p.append((origin + c) * s)
                    m.n.append(SIMD3<Float>(Float(dir.x), Float(dir.y), Float(dir.z)))
                }
                m.i += [base, base + 1, base + 2, base, base + 2, base + 3]
                byColour[v[3]] = m
            }
        }
        let root = Entity()
        for (colour, m) in byColour {
            var desc = MeshDescriptor()
            desc.positions = MeshBuffer(m.p)
            desc.normals = MeshBuffer(m.n)
            desc.primitives = .triangles(m.i)
            guard let mesh = try? MeshResource.generate(from: [desc]) else { continue }
            let (r, g, b) = rgb(colour)
            let mat = SimpleMaterial(color: UIColor(red: r, green: g, blue: b, alpha: 1),
                                     roughness: 0.85, isMetallic: false)
            root.addChild(ModelEntity(mesh: mesh, materials: [mat]))
        }
        return root
    }
}

/// The face alone, flat, from the front: what a list row has room for.
struct VoxelFace: View {
    let model: VoxelModel
    var size: CGFloat = 44

    var body: some View {
        Canvas { ctx, box in
            // The frontmost cube of every column of the head.
            var front: [SIMD2<Int>: (z: Int, c: Int)] = [:]
            for v in model.voxels where v.count == 4 && v[1] >= model.head_y {
                let k = SIMD2<Int>(v[0], v[1])
                if front[k].map({ $0.z < v[2] }) ?? true { front[k] = (v[2], v[3]) }
            }
            guard let top = front.keys.map(\.y).max() else { return }
            let rows = top - model.head_y + 1
            let cell = min(box.width / CGFloat(model.w), box.height / CGFloat(rows))
            let dx = (box.width - cell * CGFloat(model.w)) / 2
            for (k, v) in front {
                let (r, g, b) = rgb(v.c)
                let rect = CGRect(x: dx + CGFloat(k.x) * cell, y: CGFloat(top - k.y) * cell,
                                  width: cell + 0.5, height: cell + 0.5)
                ctx.fill(Path(rect), with: .color(Color(red: r, green: g, blue: b)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
