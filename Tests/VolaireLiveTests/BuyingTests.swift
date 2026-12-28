import Foundation
import Testing
@testable import VolaireLive

/// What buys needs a press of the user's own, in whatever words a shop says it.
struct BuyingTests {
    @Test func everyWordForItNeedsAHand() throws {
        for name in ["Satın al", "SATIN AL", "Hemen satın al", "Satın alın", "Bileti satın al", "Premium satın al", "Satın almayı tamamla", "Satın almayı onayla", "Satın alma işlemini tamamla", "Şimdi al", "Hemen al", "Alışverişi tamamla", "Siparişi tamamla", "Siparişi onayla",
                     "Sipariş ver", "Ödemeyi tamamla", "Ödeme yap", "Öde", "Kartla öde", "Abone ol", "Rezervasyonu tamamla", "Teklif ver", "Buy now", "Complete purchase", "Finish purchase", "Place order", "Confirm and pay", "Pay now",
                     "Kaufen", "Jetzt kaufen", "Kauf abschließen", "Zahlungspflichtig bestellen", "Finalizar compra", "Valider la commande"] {
            var target = Target(app: "Google Chrome", bundle: "com.google.Chrome", role: "AXButton", names: [name])
            target.page = "example.com/marka"
            #expect(Consequence.judge(try Step.parse("click 10,10 \(name)"), on: target).matter?.needsHand == true, "\(name)")
        }
    }

    @Test func aPageForItHandlesMoney() {
        for (page, title) in [("example.com/satin-al", "Marka"), ("example.com/a", "Satın Al – Örnek"), ("example.com/odeme", "Marka")] {
            var target = Target(app: "Google Chrome", bundle: "com.google.Chrome", window: title, role: "AXButton", names: ["Devam"])
            target.page = page
            #expect(Places.handlesMoney(target), "\(page) \(title)")
        }
    }
}
