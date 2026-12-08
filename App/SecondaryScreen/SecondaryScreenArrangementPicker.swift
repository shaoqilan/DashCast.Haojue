import UIKit

/// 选择将哪些已安装主题添加到切换编排，保持勾选的顺序。
final class SecondaryScreenArrangementPicker: UITableViewController {
    private let themes: [InstrumentThemeStore.Theme]
    private let onAdd: ([String]) -> Void
    private var selected: [String] = []

    init(themes: [InstrumentThemeStore.Theme], onAdd: @escaping ([String]) -> Void) {
        self.themes = themes
        self.onAdd = onAdd
        super.init(style: .insetGrouped)
        title = "添加已安装主题"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "添加", style: .done, target: self, action: #selector(add))
        navigationItem.rightBarButtonItem?.isEnabled = false
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return themes.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let theme = themes[indexPath.row]
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = theme.name
        content.secondaryText = "版本 \(theme.version)"
        cell.contentConfiguration = content
        let checked = selected.contains(theme.id)
        cell.accessoryType = checked ? .checkmark : .none
        if checked { cell.accessibilityTraits.insert(.selected) }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let id = themes[indexPath.row].id
        if let index = selected.firstIndex(of: id) { selected.remove(at: index) }
        else { selected.append(id) }
        tableView.reloadRows(at: [indexPath], with: .none)
        navigationItem.rightBarButtonItem?.isEnabled = !selected.isEmpty
    }

    @objc private func add() {
        onAdd(selected)
        close()
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
