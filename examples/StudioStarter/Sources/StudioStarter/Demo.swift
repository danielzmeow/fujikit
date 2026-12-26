import Foundation
import FujiKit
import FujiPreviewKit

enum Demo {
    static func photos() throws -> [Photo] {
        try (0..<3).map { index in
            var pixels = [Float]()
            for y in 0..<40 {
                for x in 0..<64 {
                    pixels += [Float(x) / 63, Float(y) / 39, Float(index + 1) / 4]
                }
            }
            let frame = try CameraRGB(model: "X100VI", width: 64, height: 40, linearRGB: pixels)
            let sample = PreviewSample(id: "sample-\(index+1)", image: frame, firmware: "1.10")
            // Each synthetic RAF is distinguishable in the fake transport's upload trace.
            return Photo(sample: sample, raf: FakeRawConvCamera.tinyRAF(size: 4096 + index))
        }
    }

    static func selection(_ sim: FilmSimulation) throws -> Selection {
        let recipe = Recipe(name: "Demo", filmSim: sim, grain: .weakSmall, highlight: -1, shadow: 1)
        let archive = try RecipeArchive(recipe: recipe)
        return Selection(archive: try RecipeArchive.decode(archive.encoded()))
    }

    struct Receipt {
        let selection: Selection
        var approximations: [String] = []
        var refinements: [String] = []
    }

    @MainActor
    static func run(camera: FakeRawConvCamera) async throws -> Receipt {
        let catalog = try PreviewCatalog.bundled()
        let inputs = try photos()
        let (updates, sink) = AsyncStream<PreviewUpdate>.makeStream(bufferingPolicy: .bufferingNewest(6))
        let studio = try Studio(catalog: catalog, photos: inputs, camera: camera) { sink.yield($0) }
        defer { sink.finish() }
        do {
            studio.select(try selection(.provia))
            studio.select(try selection(.velvia))
            let selected = try selection(.classicChrome)
            let winning = studio.select(selected)
            var receipt = Receipt(selection: selected)
            for await update in updates {
                guard update.requestID == winning else { throw StudioError.incompleteRun }
                switch update.result {
                case .approximation:
                    receipt.approximations.append(update.sampleID)
                    if update.isLast {
                        // Rehearse a single, separate Refine button press after
                        // proving every edit so far has been entirely local.
                        guard await !camera.opened, try studio.refine(winning) else {
                            throw StudioError.incompleteRun
                        }
                    }
                case .refinement:
                    receipt.refinements.append(update.sampleID)
                    if update.isLast {
                        guard receipt.approximations == inputs.map(\.sample.id),
                              receipt.refinements == receipt.approximations else {
                            throw StudioError.incompleteRun
                        }
                        await studio.close()
                        return receipt
                    }
                case .failure(let stage, let error):
                    throw StudioError.failed(stage, error)
                }
            }
            throw CancellationError()
        } catch {
            await studio.close()
            throw error
        }
    }
}

@main
enum StudioStarter {
    static func main() async {
        guard CommandLine.arguments.count == 1 else {
            print("This rehearsal takes no arguments and uses only a simulated camera.")
            exit(2)
        }
        do {
            let result = try await Demo.run(camera: FakeRawConvCamera())
            print("Offline · 3 quick edits → \(result.selection.lookID) · \(result.approximations.count) sample previews")
            print("Base simulation only · settings omitted from previews")
            print(result.selection.unmodeled.joined(separator: ", "))
            print("One simulated Refine action · read-only slot client and RAW converter shared one session")
            print("\(result.refinements.count) canned JPEGs · cleanup confirmed · session closed")
            print("No camera connected. Simulated JPEGs carry no evidence of camera color.")
        } catch {
            print("Rehearsal stopped. Check the settings, simulated session and output validation.")
            exit(1)
        }
    }
}
