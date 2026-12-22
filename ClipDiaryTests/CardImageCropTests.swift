import XCTest
@testable import ClipDiary

/// Cropping an image on a card: the stored format, the rendered result, and
/// the geometry that keeps the element's box the picture's shape.
@MainActor
final class CardImageCropTests: XCTestCase {
    private let canvas = CGSize(width: 1600, height: 900)

    // MARK: - Stored format

    func testCardsSavedBeforeCroppingStillOpen() throws {
        let json = """
        {"id":"5B0E6E0C-6B5C-4F6E-9B0E-0D8C8A3B1F11","name":"Old","aspect":"landscape",
         "elements":[{"id":"0B0E6E0C-6B5C-4F6E-9B0E-0D8C8A3B1F12",
                      "frame":{"x":0.1,"y":0.2,"width":0.5,"height":0.5},
                      "kind":{"image":{"assetID":"a.jpg"}}}]}
        """
        let doc = try JSONDecoder().decode(CardDocument.self, from: Data(json.utf8))
        XCTAssertEqual(doc.elements.first?.imageAssetID, "a.jpg")
        XCTAssertNil(doc.elements.first?.imageCrop)
    }

    func testCropSurvivesSaving() throws {
        let crop = CropRect(x: 0.25, y: 0, width: 0.5, height: 1)
        let doc = CardDocument(name: "New", aspect: .landscape, elements: [
            CardElement(frame: .full, kind: .image(assetID: "a.jpg", crop: crop)),
        ])
        let copy = try JSONDecoder().decode(CardDocument.self, from: JSONEncoder().encode(doc))
        XCTAssertEqual(copy, doc)
    }

    // MARK: - Rendering

    func testOnlyTheCroppedPartIsDrawn() throws {
        // Left half red, right half blue; top-left quarter green.
        let asset = try image(width: 200, height: 100) { ctx in
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
            ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 50, width: 100, height: 50))
        }
        func render(_ crop: CropRect?) throws -> CGImage {
            let doc = CardDocument(name: "c", aspect: .landscape, elements: [
                CardElement(frame: .full, kind: .image(assetID: "a", crop: crop)),
            ])
            return try XCTUnwrap(CardRenderer.drawCard(doc, assets: ["a": asset],
                                                       size: CGSize(width: 200, height: 100)))
        }
        let whole = try render(nil)
        XCTAssertEqual(try pixel(whole, x: 50, y: 25), [0, 255, 0])
        XCTAssertEqual(try pixel(whole, x: 50, y: 75), [255, 0, 0])
        XCTAssertEqual(try pixel(whole, x: 150, y: 50), [0, 0, 255])

        // The top-left quarter (top-left origin) fills the card.
        let quarter = try render(CropRect(x: 0, y: 0, width: 0.5, height: 0.5))
        for (x, y) in [(10, 10), (190, 10), (10, 90), (190, 90)] {
            XCTAssertEqual(try pixel(quarter, x: x, y: y), [0, 255, 0])
        }
    }

    func testCroppedImagesDecodeLargeEnoughToStaySharp() {
        XCTAssertEqual(CardRenderer.decodePixels(maxPixel: 1000, crop: nil), 1000)
        XCTAssertEqual(CardRenderer.decodePixels(maxPixel: 1000, crop: .full), 1000)
        XCTAssertEqual(CardRenderer.decodePixels(
            maxPixel: 1000, crop: CropRect(x: 0, y: 0, width: 0.4, height: 0.3)), 4000)
        XCTAssertEqual(CardRenderer.decodePixels(
            maxPixel: 1920, crop: CropRect(x: 0, y: 0, width: 0.05, height: 0.05)), 6000)
    }

    // MARK: - Box geometry

    func testHuggingMatchesWhereThePictureIsDrawn() {
        // A square picture in a wide box: full height, centered.
        let ratio = CropRect.full.unitRatio(imageSize: CGSize(width: 10, height: 10), canvas: canvas)!
        let box = CropRect(x: 0.1, y: 0.2, width: 0.8, height: 0.5).hugging(unitRatio: ratio)
        XCTAssertEqual(box.height, 0.5, accuracy: 1e-9)
        XCTAssertEqual(box.width * canvas.width, box.height * canvas.height, accuracy: 1e-6)
        XCTAssertEqual(box.x + box.width / 2, 0.5, accuracy: 1e-9)
        XCTAssertEqual(box.y, 0.2, accuracy: 1e-9)
    }

    func testResizingHoldsShapeAndOppositeCornerAndStaysOnCanvas() {
        let box = CropRect(x: 0.3, y: 0.3, width: 0.2, height: 0.4)
        for left in [true, false] {
            for top in [true, false] {
                for ux in stride(from: -0.5, through: 1.5, by: 0.1) {
                    let r = box.resized(left: left, top: top, toX: ux, unitRatio: 0.5, minSize: 0.05)
                    XCTAssertEqual(r.width / r.height, 0.5, accuracy: 1e-9)
                    XCTAssertEqual(left ? r.x + r.width : r.x, left ? 0.5 : 0.3, accuracy: 1e-9)
                    XCTAssertEqual(top ? r.y + r.height : r.y, top ? 0.7 : 0.3, accuracy: 1e-9)
                    XCTAssertGreaterThanOrEqual(min(r.x, r.y), -1e-9)
                    XCTAssertLessThanOrEqual(max(r.x + r.width, r.y + r.height), 1 + 1e-9)
                    XCTAssertGreaterThanOrEqual(max(r.width, r.height), 0.05 - 1e-9)
                }
            }
        }
    }

    // MARK: - Helpers

    private func image(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    /// RGB at (x, y), top-left origin.
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        let i = y * image.bytesPerRow + x * 4
        return Array(data[i..<i + 3])
    }
}
