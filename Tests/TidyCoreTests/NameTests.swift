import Foundation
import Testing
@testable import TidyCore

@Suite struct NameTests {
    @Test func junkNamesGetRenamed() {
        for n in ["IMG_2775.PNG", "document (3).pdf", "download.pdf", "unnamed.jpg", "Untitled design (4).png",
                  "1732893456789.pdf", "a8f3e9c2b1d4e5f6.pdf", "WhatsApp Image 2026-11-29 at 14.02.11.jpeg",
                  "PXL_20261129_140211123.jpg", "Statement_2026-10.pdf", "invoice.pdf", "scan0001.pdf",
                  "f_3a9c1e77b2.pdf", "receipt-2391-1782.pdf", "file copy 2.docx"] {
            #expect(NameRules.needsName(n), "\(n) should be renamed")
        }
    }

    @Test func goodNamesStay() {
        for n in ["Figma-124.3.dmg", "lease-renewal.pdf", "Q3 Board Deck.pptx", "2026 Taxes.pdf", "resume.pdf",
                  "Invoice_Acme_Nov.pdf", "ChatGPT Image Nov 29.png", "tidy-mac-v2.zip", "boarding pass JFK.pdf",
                  "Q4 report.pdf", "W2 2026.pdf", "Fonts.zip", "Brand assets.zip"] {
            #expect(!NameRules.needsName(n), "\(n) should stay")
        }
    }

    @Test func cleaningModelAnswers() {
        #expect(NameRules.clean("Stripe Invoice #1043 – Nov 2026") == "stripe-invoice-1043-nov-2026")
        #expect(NameRules.clean("quicktime-player-quick-time") == "quicktime-player")
        #expect(NameRules.clean("calendar-29") == "calendar")
        #expect(NameRules.clean("permission-trigger-dy") == "permission-trigger")
        #expect(NameRules.clean("\"the-q3-board-deck.pdf\"") == "q3-board-deck")
        #expect(NameRules.clean("keep") == nil)
        #expect(NameRules.clean("29") == nil)
    }

    @Test func groundingDropsInventedWords() {
        let text = "Stripe, Inc. Invoice number 1043. Date of issue November 3, 2026. Amount due $240.00"
        #expect(NameRules.grounded("stripe-invoice-1043-nov-2026", in: text) == "stripe-invoice-1043-nov-2026")
        // "acme" and "dec" aren't in the text
        #expect(NameRules.grounded("acme-stripe-invoice-dec", in: text) == "stripe-invoice")
        // nothing real left
        #expect(NameRules.grounded("acme-contract", in: text) == nil)
        #expect(NameRules.grounded("renewal-lease-2027", in: "Lease Renewal Agreement for 2027") == "renewal-lease-2027")
    }

    @Test func yourOwnNameIsKept() {
        #expect(NameRules.manualFileName("Q3 Board Deck", original: "Screenshot 2026-11-29 at 2.44.35 PM.png") == "Q3 Board Deck.png")
        #expect(NameRules.manualFileName("  lease v2.pdf ", original: "download (2).pdf") == "lease v2.pdf")
        #expect(NameRules.manualFileName("a/b: c", original: "x.png") == "a-b- c.png")
        #expect(NameRules.manualFileName("   ", original: "x.png") == nil)
        #expect(NameRules.manualFileName(".hidden", original: "x.png") == nil)
    }

    @Test func captureTimeFromScreenshotNames() {
        let utc = TimeZone(identifier: "UTC")!
        let pm = ScreenshotNames.captureDate(from: "Screenshot 2026-11-29 at 4.51.49\u{202F}PM.png", timeZone: utc)
        let h24 = ScreenshotNames.captureDate(from: "Screenshot 2026-11-29 at 16.51.49.png", timeZone: utc)
        #expect(pm != nil && pm == h24)
        #expect(ScreenshotNames.captureDate(from: "Screenshot 2026-11-29 at 12.05.00 AM.png", timeZone: utc)
                == ScreenshotNames.captureDate(from: "Screenshot 2026-11-29 at 0.05.00.png", timeZone: utc))
        #expect(ScreenshotNames.captureDate(from: "notes.png") == nil)
    }

    @Test func fileNameKeepsExtension() {
        #expect(NameRules.fileName(slug: "stripe-invoice-1043", original: "download (2).PDF") == "stripe-invoice-1043.pdf")
    }
}
