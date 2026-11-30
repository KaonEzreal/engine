import CarPlay

/// CarPlay: 카테고리별 엔진 목록 → 탭하면 시동 + Now Playing(단수·rpm·속도 표시)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        let controller = DriveController.shared

        var seen = Set<String>()
        let categories = controller.packs.map(\.category).filter { seen.insert($0).inserted }
        let sections = categories.map { cat -> CPListSection in
            let items = controller.packs.filter { $0.category == cat }.map { pack -> CPListItem in
                let item = CPListItem(text: pack.displayName, detailText: pack.description)
                item.handler = { [weak interfaceController] _, completion in
                    controller.select(packID: pack.id)
                    if !controller.isRunning { controller.start() }
                    interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
                    completion()
                }
                return item
            }
            return CPListSection(items: items, header: cat, sectionIndexTitle: nil)
        }
        let list = CPListTemplate(title: "엔진 사운드", sections: sections)
        interfaceController.setRootTemplate(list, animated: true, completion: nil)
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        DriveController.shared.stop()
        self.interfaceController = nil
    }
}
