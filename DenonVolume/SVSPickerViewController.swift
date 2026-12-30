//
//  SVSPickerViewController.swift
//  DenonVolume
//
//  Copyright © 2020 Solodigitalis. All rights reserved.
//

import UIKit

/// Lists the SVS subs in range, and connects to the one the user taps. Goes away once connected.
class SVSPickerViewController: UITableViewController {
    private let svs: SVSController

    /// The picker, ready to present. A sheet, as covering the whole screen would disconnect the receiver.
    static func sheet(svs: SVSController) -> UIViewController {
        let navigation = UINavigationController(rootViewController: SVSPickerViewController(svs: svs))
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        return navigation
    }

    init(svs: SVSController) {
        self.svs = svs
        super.init(style: .insetGrouped)
        self.title = "Choose your SVS"
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(self.cancel))
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a storyboard")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.tableView.register(UITableViewCell.self, forCellReuseIdentifier: "sub")
        NotificationCenter.default.addObserver(self, selector: #selector(self.svsChanged), name: .svsChanged, object: nil)
    }

    @objc private func svsChanged() {
        if self.svs.isConnected {
            self.dismiss(animated: true)
        } else {
            self.tableView.reloadData()
        }
    }

    @objc private func cancel() {
        self.dismiss(animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.svs.cancelChoice() // canceled or swiped away; does nothing when a sub got connected
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.svs.list.subs.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "sub", for: indexPath)
        let sub = self.svs.list.subs[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = self.svs.list.title(for: sub)
        cell.contentConfiguration = content
        if self.svs.connectingID == sub.id {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
            cell.accessibilityValue = "Connecting"
        } else {
            cell.accessoryView = nil
            cell.accessibilityValue = nil
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if let failed = self.svs.failedChoice {
            return "Couldn't connect to \(failed.name). Make sure it's on, and that no other phone or tablet is connected to it."
        }
        return self.svs.list.subs.isEmpty ? "Looking for SVS subwoofers..." : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        self.svs.choose(self.svs.list.subs[indexPath.row])
    }
}
