// swiftlint:disable file_length

import Humidity
import RuuviLocal
import RuuviLocalization
import RuuviOntology
import RuuviService
import UIKit

// MARK: - Main View Controller
final class DashboardViewController: UIViewController {

    // MARK: - Configuration Properties
    var output: DashboardViewOutput!
    var menuPresentInteractiveTransition: UIViewControllerInteractiveTransitioning!
    var menuDismissInteractiveTransition: UIViewControllerInteractiveTransitioning!
    var measurementService: RuuviServiceMeasurement!
    var flags: RuuviLocalFlags!
    var marketingConsentPromptCoordinator: MarketingConsentPromptCoordinator?

    // MARK: - Data Properties
    var isAuthorized: Bool = false {
        didSet {
            noSensorView.updateView(userSignedIn: isAuthorized)
        }
    }

    var dashboardType: DashboardType! {
        didSet {
            refreshViewMenus()
            updateSnapshot(redrawLayout: true, animated: false)
        }
    }

    var dashboardTapActionType: DashboardTapActionType! {
        didSet {
            refreshViewMenus()
        }
    }

    var dashboardSortingType: DashboardSortingType! {
        didSet {
            refreshViewMenus()
        }
    }

    var isRefreshing: Bool = false {
        didSet {
            updateActivityIndicator()
        }
    }

    var shouldShowSignInBanner: Bool = false {
        didSet {
            showNoSignInBannerIfNeeded()
        }
    }

    // MARK: - Private Properties
    private(set) var snapshots: [RuuviTagCardSnapshot] = []
    private var dataSource:
        UICollectionViewDiffableDataSource<MasonrySection, RuuviTagCardSnapshot>!
    private let heightCache = DashboardCardHeightCache()

    // MARK: - UI Properties
    private lazy var noSensorView: NoSensorView = {
        let view = NoSensorView()
        view.backgroundColor = RuuviColor.dashboardCardBG.color
        view.layer.cornerRadius = 12
        view.clipsToBounds = true
        view.delegate = self
        return view
    }()

    private lazy var ruuviLogoView: UIImageView = {
        let iv = UIImageView(
            image: RuuviAsset.ruuviLogo.image.withRenderingMode(.alwaysTemplate),
            contentMode: .scaleAspectFit
        )
        iv.backgroundColor = .clear
        iv.tintColor = RuuviColor.logoTintColor.color
        return iv
    }()

    private lazy var menuButton: RuuviCustomButton = {
        let button = RuuviCustomButton(
            icon: RuuviAsset.baselineMenuWhite48pt.image,
            tintColor: RuuviColor.menuTintColor.color,
            iconSize: .init(width: 36, height: 36),
            leadingPadding: 6,
            trailingPadding: 6
        )
        button.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleMenuButtonTap))
        )
        return button
    }()

    private lazy var viewButton: RuuviContextMenuButton = .init(
        menu: viewToggleMenuOptions(),
        titleColor: RuuviColor.dashboardIndicator.color,
        title: RuuviLocalization.view,
        icon: RuuviAsset.arrowDropDown.image,
        iconTintColor: RuuviColor.logoTintColor.color,
        iconSize: .init(width: 14, height: 14),
        preccedingIcon: false
    )

    private lazy var dashboardSignInBannerView: DashboardSignInBannerView = {
        let view = DashboardSignInBannerView()
        view.delegate = self
        return view
    }()

    private lazy var collectionView: UICollectionView = {
        let layout = MasonryReorderableLayout()
        layout.delegate = self

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.showsVerticalScrollIndicator = false
        cv.delegate = self
        cv.alwaysBounceVertical = true
        cv.refreshControl = refresher
        return cv
    }()

    private lazy var refresher: UIRefreshControl = {
        let rc = UIRefreshControl()
        rc.tintColor = RuuviColor.tintColor.color
        rc.layer.zPosition = -1
        rc.alpha = 0
        rc.addTarget(self, action: #selector(handleRefreshValueChanged), for: .valueChanged)
        return rc
    }()

    private lazy var activityIndicator: UIActivityIndicatorView = {
        let ai = UIActivityIndicatorView(style: .medium)
        ai.color = RuuviColor.dashboardIndicator.color
        ai.hidesWhenStopped = true
        return ai
    }()

    // MARK: - Search UI
    private lazy var searchButton: RuuviCustomButton = {
        let button = RuuviCustomButton(
            icon: UIImage(systemName: "magnifyingglass"),
            tintColor: RuuviColor.dashboardIndicator.color,
            iconSize: .init(width: 20, height: 20),
            leadingPadding: 4,
            trailingPadding: 4
        )
        button.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleSearchButtonTap))
        )
        return button
    }()

    private lazy var searchTextField: UITextField = {
        let tf = UITextField()
        tf.placeholder = RuuviLocalization.sensorSearchPlaceholder
        tf.backgroundColor = RuuviColor.dashboardCardBG.color
        tf.textColor = RuuviColor.dashboardIndicator.color
        tf.clearButtonMode = .whileEditing
        tf.returnKeyType = .search
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.layer.cornerRadius = 8
        tf.layer.masksToBounds = true
        let leftPadding = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 0))
        tf.leftView = leftPadding
        tf.leftViewMode = .always
        tf.rightView = searchLoadingIndicator
        tf.rightViewMode = .always
        tf.delegate = self
        tf.addTarget(self, action: #selector(searchTextChanged(_:)), for: .editingChanged)
        return tf
    }()

    private lazy var searchCancelButton: UIButton = {
        let btn = UIButton(type: .system)
        btn.setTitle(RuuviLocalization.cancel, for: .normal)
        btn.setTitleColor(RuuviColor.tintColor.color, for: .normal)
        btn.addTarget(self, action: #selector(handleSearchCancelTap), for: .touchUpInside)
        return btn
    }()

    private lazy var searchLoadingIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.color = RuuviColor.dashboardIndicator.color
        indicator.hidesWhenStopped = true
        indicator.alpha = 0
        return indicator
    }()

    private lazy var searchContainerView: UIView = {
        let container = UIView()
        container.backgroundColor = .clear

        container.addSubview(searchTextField)
        container.addSubview(searchCancelButton)

        searchTextField.translatesAutoresizingMaskIntoConstraints = false
        searchCancelButton.translatesAutoresizingMaskIntoConstraints = false
        searchCancelButton.setContentHuggingPriority(.required, for: .horizontal)
        searchCancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        NSLayoutConstraint.activate([
            searchTextField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            searchTextField.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            searchTextField.heightAnchor.constraint(equalToConstant: 32),
            searchTextField.trailingAnchor.constraint(
                equalTo: searchCancelButton.leadingAnchor,
                constant: -8
            ),

            searchCancelButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            searchCancelButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        return container
    }()

    // MARK: - Custom Header View (iOS 26+)
    private lazy var customHeaderView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        return view
    }()

    private lazy var headerLeftContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isUserInteractionEnabled = true
        return view
    }()

    // MARK: - Constraints
    private var customHeaderHeightConstraint: NSLayoutConstraint?
    private var showSignInBannerConstraint: NSLayoutConstraint!
    private var hideSignInBannerConstraint: NSLayoutConstraint!

    // MARK: - Refresh Control Properties
    private var isListRefreshable: Bool = true
    private var isPulling: Bool = false
    private var isContextMenuPresented: Bool = false
    private let measurementWarningPresenter = MeasurementWarningPresenter()

    // MARK: - Drag and reorder Properties
    private var currentSnapshotIdentifiers: [RuuviTagCardSnapshot] = []
    private var isDragSessionInProgress: Bool = false
    private var isReadyForAnimations: Bool = false

    // MARK: - Search Properties
    private var searchText: String = ""
    private var isSearchActive: Bool = false
    private var searchDebounceWorkItem: DispatchWorkItem?
    private var savedLeftBarButtonItem: UIBarButtonItem?
    private var savedRightBarButtonItem: UIBarButtonItem?
    private var savedTitleView: UIView?
    /// iOS 16-25: the width given to the search field in the navigation bar.
    private var legacySearchFieldWidth: CGFloat = 0
    private var hasAppliedInitialNonEmptySnapshot = false

    // MARK: - Resizing Properties
    private var resizeState = ResizeState()

    // MARK: - iPhone Duo vertical bar
    /// `true` while the header actions are shown in the system vertical bar (iPhone Duo only).
    private var isVerticalBarChromeApplied = false
    private var logoLeadingToMenuConstraint: NSLayoutConstraint?
    private var logoLeadingToContainerConstraint: NSLayoutConstraint?

    private lazy var menuBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: RuuviDuoStrings.menu,
            image: RuuviAsset.baselineMenuWhite48pt.image.ruuviBarIcon(),
            target: self,
            action: #selector(handleMenuButtonTap)
        )
        item.tintColor = RuuviColor.menuTintColor.color
        return item
    }()

    private lazy var viewBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: RuuviLocalization.view,
            image: UIImage(systemName: "square.grid.2x2"),
            primaryAction: nil,
            menu: viewToggleMenuOptions()
        )
        item.tintColor = RuuviColor.dashboardIndicator.color
        if #available(iOS 27.0, *) {
            item.visibilityPriority = .high
        }
        return item
    }()

    private lazy var searchBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: RuuviDuoStrings.search,
            image: UIImage(systemName: "magnifyingglass"),
            target: self,
            action: #selector(handleSearchButtonTap)
        )
        item.tintColor = RuuviColor.dashboardIndicator.color
        return item
    }()

    // MARK: - Observers
    private var appDidBecomeActiveToken: NSObjectProtocol?
    private var marketingPromptActiveToken: NSObjectProtocol?

    // MARK: - Lifecycle
    deinit {
        cleanup()
    }
}

// MARK: - View Lifecycle
extension DashboardViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        setupViewController()
        registerVerticalBarObserver()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let shouldAnimateTransition = shouldAnimate(animated)
        if #available(iOS 26.0, *) {
            applyVerticalBarChrome(updateNavigationBarVisibility: false)
            // The navigation bar only shows on iPhone Duo, where it hosts the vertical bar.
            navigationController?.setNavigationBarHidden(
                !isVerticalBarChromeApplied,
                animated: shouldAnimateTransition
            )
        } else {
            navigationController?.makeTransparent()
        }
        output.viewWillAppear()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isReadyForAnimations = true
        AppUtility.lockOrientation(.all)
        showMarketingConsentPromptIfNeeded()
    }

    func showMarketingConsentPromptIfNeeded() {
        marketingConsentPromptCoordinator?.presentIfNeeded(from: self)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        measurementWarningPresenter.dismiss(animated: false)
        let shouldAnimateTransition = shouldAnimate(animated)
        if #available(iOS 26.0, *) {
            navigationController?.setNavigationBarHidden(false, animated: shouldAnimateTransition)
        } else {
            navigationController?.resetStyleToDefault()
        }
        output.viewWillDisappear()
    }

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        // The masonry layout reflows by itself on every bounds change, and card heights depend only
        // on the width. So this animated reconfigure of every card is skipped when the width stays
        // the same, and while the window is being resized live (iPadOS 26+), where size transitions
        // come far more often. A rotation always changes the width, so rotating is unchanged.
        guard size.width != view.bounds.width, !isWindowInteractivelyResizing else { return }
        updateSnapshot(redrawLayout: false, animated: shouldAnimate(true))
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        resizeState.headerWindowControlsInset?.update()
        endDragIfCollectionViewResized()
        updateLegacySearchFieldWidthIfNeeded()
        if isSearchActive { updateCollectionViewKeyboardInset() }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        // The masonry layout bakes the collection view's bottom safe area (home indicator) into its
        // section insets, so a safe-area change without a size change must re-run the layout too.
        collectionView.collectionViewLayout.invalidateLayout()
    }
}

// MARK: - Setup Methods
private extension DashboardViewController {
    func shouldAnimate(_ animated: Bool) -> Bool {
        return isReadyForAnimations && animated
    }

    func setupViewController() {
        setupUI()
        setupDataSource()
        configureAlertRefreshOnAppDidBecomeActive()
        configureMarketingPromptOnAppDidBecomeActive()
        configureKeyboardTracking()
        localize()
        output.viewDidLoad()
    }

    func setupUI() {
        view.backgroundColor = RuuviColor.dashboardBG.color
        setupHeaderView()
        setupNoSensorView()
        setupContentView()
    }

    func setupNoSensorView() {
        view.addSubview(noSensorView)
        if #available(iOS 26.0, *) {
            noSensorView.anchor(
                top: customHeaderView.bottomAnchor,
                leading: view.safeLeftAnchor,
                bottom: view.safeBottomAnchor,
                trailing: view.safeRightAnchor,
                padding: .init(top: 12, left: 12, bottom: 12, right: 12)
            )
        } else {
            noSensorView.anchor(
                top: view.safeTopAnchor,
                leading: view.safeLeftAnchor,
                bottom: view.safeBottomAnchor,
                trailing: view.safeRightAnchor,
                padding: .init(top: 12, left: 12, bottom: 12, right: 12)
            )
        }
        noSensorView.isHidden = true
    }

    func setupHeaderView() {
        if #available(iOS 26.0, *) {
            setupCustomHeaderView()
        } else {
            setupNavigationBarItems()
        }
    }

    func setupNavigationBarItems() {
        let leftBarButtonView = createLeftBarButtonView()
        let rightBarButtonView = createRightBarButtonView()
        let titleView = createTitleView()

        navigationItem.titleView = titleView
        navigationItem.leftBarButtonItem = UIBarButtonItem(customView: leftBarButtonView)
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: rightBarButtonView)
    }

    @available(iOS 26.0, *)
    // swiftlint:disable:next function_body_length
    func setupCustomHeaderView() {
        view.addSubview(customHeaderView)
        customHeaderView.translatesAutoresizingMaskIntoConstraints = false

        let customHeaderLeading = customHeaderView.leadingAnchor
            .constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)
        // Moves clear of the window controls of an iPadOS window that doesn't fill the screen (the
        // navigation bar this header replaces would avoid them); a no-op on iPhone and full-screen iPad.
        resizeState.headerWindowControlsInset = RuuviWindowControlsInsetUpdater(
            constraint: customHeaderLeading,
            in: view
        )
        NSLayoutConstraint.activate([
            customHeaderView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            customHeaderLeading,
            customHeaderView.trailingAnchor
                .constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            customHeaderView.heightAnchor.constraint(equalToConstant: 44),
        ])

        // Left side: Menu button + Ruuvi logo
        customHeaderView.addSubview(headerLeftContainer)
        let logoLeadingToMenu = ruuviLogoView.leadingAnchor.constraint(
            equalTo: menuButton.trailingAnchor,
            constant: 4
        )
        logoLeadingToMenuConstraint = logoLeadingToMenu

        menuButton.translatesAutoresizingMaskIntoConstraints = false
        menuButton.isUserInteractionEnabled = true
        headerLeftContainer.addSubview(menuButton)

        ruuviLogoView.translatesAutoresizingMaskIntoConstraints = false
        headerLeftContainer.addSubview(ruuviLogoView)

        NSLayoutConstraint.activate([
            headerLeftContainer.leadingAnchor.constraint(
                equalTo: customHeaderView.leadingAnchor,
                constant: 4
            ),
            headerLeftContainer.centerYAnchor.constraint(equalTo: customHeaderView.centerYAnchor),
            headerLeftContainer.heightAnchor.constraint(equalToConstant: 44),

            menuButton.leadingAnchor
                .constraint(equalTo: headerLeftContainer.leadingAnchor, constant: 4),
            menuButton.centerYAnchor.constraint(equalTo: headerLeftContainer.centerYAnchor),

            logoLeadingToMenu,
            ruuviLogoView.centerYAnchor.constraint(equalTo: headerLeftContainer.centerYAnchor),
            ruuviLogoView.widthAnchor.constraint(equalToConstant: 90),
            ruuviLogoView.heightAnchor.constraint(equalToConstant: 22),
            ruuviLogoView.trailingAnchor.constraint(equalTo: headerLeftContainer.trailingAnchor),
        ])
        // iPhone Duo vertical bar mode: the menu button moves to the bar, the logo moves left.
        logoLeadingToContainerConstraint = ruuviLogoView.leadingAnchor.constraint(
            equalTo: headerLeftContainer.leadingAnchor,
            constant: 8
        )

        // Center: Activity indicator
        customHeaderView.addSubview(activityIndicator)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: customHeaderView.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: customHeaderView.centerYAnchor),
        ])

        // Right side: View button (and optional search button)
        customHeaderView.addSubview(viewButton)
        viewButton.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            viewButton.trailingAnchor.constraint(equalTo: customHeaderView.trailingAnchor, constant: -16),
            viewButton.centerYAnchor.constraint(equalTo: customHeaderView.centerYAnchor),
            viewButton.heightAnchor.constraint(equalToConstant: 32),
        ])

        if flags.showDashboardSensorSearch {
            customHeaderView.addSubview(searchButton)
            searchButton.translatesAutoresizingMaskIntoConstraints = false

            NSLayoutConstraint.activate([
                searchButton.trailingAnchor.constraint(equalTo: viewButton.leadingAnchor, constant: -4),
                searchButton.centerYAnchor.constraint(equalTo: customHeaderView.centerYAnchor),
                searchButton.widthAnchor.constraint(equalToConstant: 36),
                searchButton.heightAnchor.constraint(equalToConstant: 32),
            ])

            // Search overlay - covers the full header when search is active
            customHeaderView.addSubview(searchContainerView)
            searchContainerView.translatesAutoresizingMaskIntoConstraints = false
            searchContainerView.isHidden = true
            searchContainerView.alpha = 0

            NSLayoutConstraint.activate([
                searchContainerView.topAnchor.constraint(equalTo: customHeaderView.topAnchor),
                searchContainerView.leadingAnchor.constraint(equalTo: customHeaderView.leadingAnchor),
                searchContainerView.trailingAnchor.constraint(equalTo: customHeaderView.trailingAnchor),
                searchContainerView.bottomAnchor.constraint(equalTo: customHeaderView.bottomAnchor),
            ])
        }
    }

    func createLeftBarButtonView() -> UIView {
        let leftBarButtonView = UIView(color: .clear)

        leftBarButtonView.addSubview(menuButton)
        menuButton.anchor(
            top: leftBarButtonView.topAnchor,
            leading: leftBarButtonView.leadingAnchor,
            bottom: leftBarButtonView.bottomAnchor,
            trailing: nil,
            padding: .init(top: 0, left: -16, bottom: 0, right: 0)
        )

        leftBarButtonView.addSubview(ruuviLogoView)
        ruuviLogoView.anchor(
            top: nil,
            leading: menuButton.trailingAnchor,
            bottom: nil,
            trailing: leftBarButtonView.trailingAnchor,
            padding: .init(top: 0, left: 0, bottom: 0, right: 0),
            size: .init(width: 90, height: 22)
        )
        ruuviLogoView.centerYInSuperview()

        return leftBarButtonView
    }

    func createRightBarButtonView() -> UIView {
        let rightBarButtonView = UIView(color: .clear)

        if flags.showDashboardSensorSearch {
            rightBarButtonView.addSubview(searchButton)
            searchButton.anchor(
                top: rightBarButtonView.topAnchor,
                leading: rightBarButtonView.leadingAnchor,
                bottom: rightBarButtonView.bottomAnchor,
                trailing: nil,
                size: .init(width: 36, height: 32)
            )
            rightBarButtonView.addSubview(viewButton)
            viewButton.anchor(
                top: rightBarButtonView.topAnchor,
                leading: searchButton.trailingAnchor,
                bottom: rightBarButtonView.bottomAnchor,
                trailing: rightBarButtonView.trailingAnchor,
                padding: .init(top: 0, left: 4, bottom: 0, right: 4),
                size: .init(width: 0, height: 32)
            )
        } else {
            rightBarButtonView.addSubview(viewButton)
            viewButton.anchor(
                top: rightBarButtonView.topAnchor,
                leading: rightBarButtonView.leadingAnchor,
                bottom: rightBarButtonView.bottomAnchor,
                trailing: rightBarButtonView.trailingAnchor,
                padding: .init(top: 0, left: 0, bottom: 0, right: 4),
                size: .init(width: 0, height: 32)
            )
        }

        return rightBarButtonView
    }

    func createTitleView() -> UIView {
        let titleView = UIView(color: .clear)
        titleView.addSubview(activityIndicator)
        activityIndicator.fillSuperview()
        return titleView
    }

    func setupContentView() {
        setupSignInBanner()
        setupCollectionView()
        setupPanGesture()
    }

    func setupSignInBanner() {
        view.addSubview(dashboardSignInBannerView)
        if #available(iOS 26.0, *) {
            dashboardSignInBannerView.anchor(
                top: customHeaderView.bottomAnchor,
                leading: view.safeLeftAnchor,
                bottom: nil,
                trailing: view.safeRightAnchor
            )
        } else {
            dashboardSignInBannerView.anchor(
                top: view.safeTopAnchor,
                leading: view.safeLeftAnchor,
                bottom: nil,
                trailing: view.safeRightAnchor
            )
        }
        dashboardSignInBannerView.alpha = 0
    }

    func setupCollectionView() {
        view.addSubview(collectionView)
        collectionView.anchor(
            top: nil,
            leading: view.safeLeftAnchor,
            bottom: view.bottomAnchor,
            trailing: view.safeRightAnchor,
            padding: .init(top: 0, left: 6, bottom: 0, right: 6)
        )

        setupCollectionViewConstraints()
        registerCollectionViewCell()
    }

    func setupCollectionViewConstraints() {
        showSignInBannerConstraint = collectionView.topAnchor.constraint(
            equalTo: dashboardSignInBannerView.bottomAnchor,
            constant: 8
        )

        if #available(iOS 26.0, *) {
            hideSignInBannerConstraint = collectionView.topAnchor.constraint(
                equalTo: customHeaderView.bottomAnchor,
                constant: 4
            )
        } else {
            hideSignInBannerConstraint = collectionView.topAnchor.constraint(
                equalTo: view.safeTopAnchor,
                constant: 4
            )
        }
        hideSignInBannerConstraint.isActive = true
    }

    func registerCollectionViewCell() {
        collectionView.register(
            DashboardCell.self,
            forCellWithReuseIdentifier: Constants.CellIdentifiers.dashboardCell
        )
    }

    func setupPanGesture() {
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePanGesture(_:)))
        panGesture.delegate = self
        collectionView.addGestureRecognizer(panGesture)
    }
}

// MARK: - Data Source Setup
private extension DashboardViewController {
    func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<MasonrySection, RuuviTagCardSnapshot>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, snapshot in
            self?.configureCell(collectionView: collectionView, indexPath: indexPath, snapshot: snapshot)
        }

        applyInitialSnapshot()
        configureMasonryLayout()
    }

    func configureCell(
        collectionView: UICollectionView,
        indexPath: IndexPath,
        snapshot: RuuviTagCardSnapshot
    ) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: Constants.CellIdentifiers.dashboardCell,
            for: indexPath
        ) as? DashboardCell else {
            return UICollectionViewCell()
        }

        cell.delegate = self
        cell
            .configure(
                with: snapshot,
                dashboardType: dashboardType
            )
        cell.setMenu(cardContextMenuOption(for: indexPath))
        return cell
    }

    func applyInitialSnapshot() {
        var initialSnapshot = NSDiffableDataSourceSnapshot<MasonrySection, RuuviTagCardSnapshot>()
        initialSnapshot.appendSections([.main])
        dataSource.apply(initialSnapshot, animatingDifferences: false)
    }

    func configureMasonryLayout() {
        if let layout = collectionView.collectionViewLayout as? MasonryReorderableLayout {
            layout.setDataSource(dataSource)
        }
    }
}

// MARK: - Observer Management
private extension DashboardViewController {
    func cleanup() {
        appDidBecomeActiveToken?.invalidate()
        marketingPromptActiveToken?.invalidate()
        searchDebounceWorkItem?.cancel()
    }

    func configureMarketingPromptOnAppDidBecomeActive() {
        marketingPromptActiveToken?.invalidate()
        marketingPromptActiveToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.showMarketingConsentPromptIfNeeded() }
    }

    func configureAlertRefreshOnAppDidBecomeActive() {
        appDidBecomeActiveToken?.invalidate()
        appDidBecomeActiveToken = nil
        appDidBecomeActiveToken = NotificationCenter
                .default
                .addObserver(
                    forName: UIApplication.willEnterForegroundNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.refreshVisibleAlertStates()
                }
    }

    /// A hidden, zero-size view pinned to the keyboard layout guide, so every change of the docked
    /// keyboard in this window runs a layout pass (see `updateCollectionViewKeyboardInset()`).
    func configureKeyboardTracking() {
        let keyboardTracker = UIView()
        keyboardTracker.isHidden = true
        keyboardTracker.isUserInteractionEnabled = false
        keyboardTracker.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardTracker)
        NSLayoutConstraint.activate([
            keyboardTracker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardTracker.widthAnchor.constraint(equalToConstant: 0),
            keyboardTracker.heightAnchor.constraint(equalToConstant: 0),
            keyboardTracker.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    func refreshVisibleAlertStates() {
        let visibleIndexPaths = collectionView.indexPathsForVisibleItems
        for indexPath in visibleIndexPaths {
            if let cell = collectionView.cellForItem(at: indexPath) as? DashboardCell {
                cell.refreshAlertStateIfNeeded()
            }
        }
    }
}

// MARK: - Data Management
private extension DashboardViewController {
    func updateData(
        with newSnapshots: [RuuviTagCardSnapshot],
        animated: Bool = true
    ) {
        if let sensorID = measurementWarningPresenter.sensorID,
           !newSnapshots.contains(where: { $0.id == sensorID }) {
            measurementWarningPresenter.dismiss()
        }
        guard !isDragSessionInProgress, !isContextMenuPresented else { return }
        let shouldAnimateDiff = shouldAnimate(animated) && hasAppliedInitialNonEmptySnapshot

        var snapshot = NSDiffableDataSourceSnapshot<MasonrySection, RuuviTagCardSnapshot>()
        snapshot.appendSections([.main])
        snapshot.appendItems(newSnapshots)
        dataSource.apply(snapshot, animatingDifferences: shouldAnimateDiff)

        if !hasAppliedInitialNonEmptySnapshot, !newSnapshots.isEmpty {
            hasAppliedInitialNonEmptySnapshot = true
        }
    }

    func updateActivityIndicator() {
        if isRefreshing {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
        }
    }
}

// MARK: - Collection View Management
private extension DashboardViewController {
    func updateSnapshot(redrawLayout: Bool, animated: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.isDragSessionInProgress,
            !self.isContextMenuPresented else { return }

            if redrawLayout {
                self.heightCache.clearCache()
            }

            guard let dataSource = self.dataSource else { return }

            var newSnapshot = dataSource.snapshot()
            if redrawLayout {
                newSnapshot.reloadItems(newSnapshot.itemIdentifiers)
            } else {
                newSnapshot.reconfigureItems(newSnapshot.itemIdentifiers)
            }
            self.dataSource.apply(
                newSnapshot,
                animatingDifferences: self.shouldAnimate(animated)
            ) { [weak self] in
                if redrawLayout {
                    self?.collectionView.collectionViewLayout.invalidateLayout()
                }
            }
        }
    }
}

// MARK: - Resizing and Keyboard
private extension DashboardViewController {
    struct ResizeState {
        /// The collection view width of the last layout pass, to notice a resize while a card is dragged.
        var lastCollectionViewWidth: CGFloat = 0
        /// Keeps the iOS 26+ custom header clear of the iPadOS window controls.
        var headerWindowControlsInset: RuuviWindowControlsInsetUpdater?
    }

    /// `true` while the user resizes the window live (iPadOS 26 and later); always `false` before.
    var isWindowInteractivelyResizing: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return view.window?.windowScene?.effectiveGeometry.isInteractivelyResizing ?? false
    }

    /// The floating preview of a dragged card keeps the card's old size and position, so when the
    /// cards reflow to a new width mid-drag (rotation, window resize, iPhone Duo fold or vertical
    /// bar) the card is dropped where it is. Called from `viewDidLayoutSubviews`, where the new
    /// width is known, never from the layout's own bounds invalidation.
    func endDragIfCollectionViewResized() {
        let width = collectionView.bounds.width
        guard width != resizeState.lastCollectionViewWidth else { return }
        resizeState.lastCollectionViewWidth = width
        (collectionView.collectionViewLayout as? MasonryReorderableLayout)?.cancelDrag()
    }

    /// iOS 16-25: the search field is the navigation bar's title view, sized by its frame at
    /// activation, and the bar does not resize a frame-sized title view by itself. Keep it at the
    /// view's width minus 32pt, as at activation, after a rotation or a window resize.
    func updateLegacySearchFieldWidthIfNeeded() {
        guard isSearchActive, navigationItem.titleView === searchContainerView else { return }
        let width = view.bounds.width - 32
        guard width != legacySearchFieldWidth else { return }
        legacySearchFieldWidth = width
        searchContainerView.frame.size.width = width
        searchContainerView.superview?.invalidateIntrinsicContentSize()
        navigationController?.navigationBar.setNeedsLayout()
    }

    /// While the search field is open, the filtered cards scroll clear of the keyboard. Runs on every
    /// layout pass while searching. The keyboard layout guide follows the docked keyboard in this
    /// window (UIKit handles resized and moved windows and other screens); with no docked keyboard
    /// its top is the safe-area bottom, so the inset is 0.
    func updateCollectionViewKeyboardInset() {
        guard isSearchActive, viewIfLoaded?.window != nil else {
            setCollectionViewBottomInset(0)
            return
        }
        let overlap = collectionView.frame.maxY - view.keyboardLayoutGuide.layoutFrame.minY
        // The content is already inset by the bottom safe area (home indicator).
        setCollectionViewBottomInset(max(0, overlap - collectionView.safeAreaInsets.bottom))
    }

    func setCollectionViewBottomInset(_ inset: CGFloat) {
        guard collectionView.contentInset.bottom != inset else { return }
        collectionView.contentInset.bottom = inset
        collectionView.verticalScrollIndicatorInsets.bottom = inset
    }
}

// MARK: - Action Handlers
private extension DashboardViewController {
    @objc func handleMenuButtonTap() {
        output.viewDidTriggerMenu()
    }

    @objc func handleRefreshValueChanged() {
        isPulling = true
    }

    @objc func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .ended && isPulling {
            isPulling = false
            refresher.endRefreshing()
            output.viewDidTriggerPullToRefresh()
        }
    }

    @objc func handleSearchButtonTap() {
        activateSearch()
    }

    @objc func searchTextChanged(_ textField: UITextField) {
        searchText = textField.text ?? ""
        performSearchWithLoadingAnimation()
    }

    @objc func handleSearchCancelTap() {
        deactivateSearch()
    }
}

// MARK: - Search Management
private extension DashboardViewController {
    var displayedSnapshots: [RuuviTagCardSnapshot] {
        guard !searchText.isEmpty else { return snapshots }
        return snapshots.filter {
            $0.displayData.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    func activateSearch() {
        isSearchActive = true
        if #available(iOS 26.0, *) {
            activateSearchiOS26()
        } else {
            activateSearchLegacy()
        }
        searchTextField.becomeFirstResponder()
    }

    func deactivateSearch() {
        isSearchActive = false
        searchDebounceWorkItem?.cancel()
        searchText = ""
        searchTextField.text = ""
        searchTextField.resignFirstResponder()
        if #available(iOS 26.0, *) {
            deactivateSearchiOS26()
        } else {
            deactivateSearchLegacy()
        }
        stopSearchLoadingAnimation()
        setCollectionViewBottomInset(0)
        updateData(with: snapshots, animated: false)
    }

    func performSearchWithLoadingAnimation() {
        searchDebounceWorkItem?.cancel()
        startSearchLoadingAnimation()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            UIView.transition(
                with: self.collectionView,
                duration: 0.2,
                options: [.transitionCrossDissolve, .allowUserInteraction]
            ) {
                self.updateData(with: self.displayedSnapshots, animated: false)
            } completion: { _ in
                self.stopSearchLoadingAnimation()
            }
        }

        searchDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: workItem)
    }

    func startSearchLoadingAnimation() {
        searchLoadingIndicator.startAnimating()
        UIView.animate(withDuration: 0.15) {
            self.searchLoadingIndicator.alpha = 1
        }
    }

    func stopSearchLoadingAnimation() {
        UIView.animate(withDuration: 0.15) {
            self.searchLoadingIndicator.alpha = 0
        } completion: { _ in
            self.searchLoadingIndicator.stopAnimating()
        }
    }

    @available(iOS 26.0, *)
    func activateSearchiOS26() {
        searchContainerView.isHidden = false
        setVerticalBarItemsEnabled(false)
        UIView.animate(withDuration: 0.2) {
            self.searchContainerView.alpha = 1
            self.headerLeftContainer.alpha = 0
            self.activityIndicator.alpha = 0
            self.searchButton.alpha = 0
            self.viewButton.alpha = 0
        }
    }

    @available(iOS 26.0, *)
    func deactivateSearchiOS26() {
        setVerticalBarItemsEnabled(true)
        UIView.animate(withDuration: 0.2) {
            self.searchContainerView.alpha = 0
            self.headerLeftContainer.alpha = 1
            self.activityIndicator.alpha = 1
            self.searchButton.alpha = 1
            self.viewButton.alpha = 1
        } completion: { _ in
            self.searchContainerView.isHidden = true
        }
    }

    func activateSearchLegacy() {
        savedLeftBarButtonItem = navigationItem.leftBarButtonItem
        savedRightBarButtonItem = navigationItem.rightBarButtonItem
        savedTitleView = navigationItem.titleView

        navigationItem.setLeftBarButton(nil, animated: false)
        navigationItem.setRightBarButton(nil, animated: false)

        let width = view.bounds.width - 32
        legacySearchFieldWidth = width
        searchContainerView.frame = CGRect(x: 0, y: 0, width: width, height: 40)
        searchContainerView.alpha = 0
        navigationItem.titleView = searchContainerView
        UIView.animate(withDuration: 0.2) {
            self.searchContainerView.alpha = 1
        }
    }

    func deactivateSearchLegacy() {
        UIView.animate(withDuration: 0.2) {
            self.searchContainerView.alpha = 0
        } completion: { _ in
            self.navigationItem.titleView = self.savedTitleView
            if let left = self.savedLeftBarButtonItem {
                self.navigationItem.setLeftBarButton(left, animated: false)
            }
            if let right = self.savedRightBarButtonItem {
                self.navigationItem.setRightBarButton(right, animated: false)
            }
            self.savedLeftBarButtonItem = nil
            self.savedRightBarButtonItem = nil
            self.savedTitleView = nil
            self.searchContainerView.alpha = 1
        }
    }
}

// MARK: - iPhone Duo vertical bar
private extension DashboardViewController {
    func registerVerticalBarObserver() {
        guard #available(iOS 27.1, *) else { return }
        registerForTraitChanges(RuuviDuoLayout.traitsAffectingVerticalBar) {
            (controller: DashboardViewController, _: UITraitCollection) in
            controller.applyVerticalBarChrome(updateNavigationBarVisibility: true)
        }
    }

    /// iPhone Duo: where the system lays out bars vertically, the header buttons move into the
    /// navigation bar so they show in the vertical bar. The logo, activity indicator and search
    /// field stay in the custom header. On iPhone and iPad `isVerticalBarActive` is always false,
    /// so nothing here changes.
    func applyVerticalBarChrome(updateNavigationBarVisibility: Bool) {
        guard #available(iOS 26.0, *) else { return }
        let shouldApply = RuuviDuoLayout.isVerticalBarActive(traitCollection)
        guard shouldApply != isVerticalBarChromeApplied else { return }
        isVerticalBarChromeApplied = shouldApply

        menuButton.isHidden = shouldApply
        viewButton.isHidden = shouldApply
        searchButton.isHidden = shouldApply
        // Deactivate before activating so the two logo constraints never conflict.
        let (inactive, active) = shouldApply
            ? (logoLeadingToMenuConstraint, logoLeadingToContainerConstraint)
            : (logoLeadingToContainerConstraint, logoLeadingToMenuConstraint)
        inactive?.isActive = false
        active?.isActive = true

        if shouldApply {
            viewBarItem.menu = viewToggleMenuOptions()
            navigationItem.leftBarButtonItems = [menuBarItem]
            // Only where the header search field was installed (see `setupCustomHeaderView`).
            navigationItem.rightBarButtonItems = searchContainerView.superview != nil
                ? [viewBarItem, searchBarItem]
                : [viewBarItem]
            setVerticalBarItemsEnabled(!isSearchActive)
        } else {
            navigationItem.leftBarButtonItems = nil
            navigationItem.rightBarButtonItems = nil
        }

        if updateNavigationBarVisibility,
           viewIfLoaded?.window != nil,
           navigationController?.topViewController === self {
            navigationController?.setNavigationBarHidden(!shouldApply, animated: true)
        }
    }

    /// While search is open the header buttons are hidden; the bar items they moved to follow.
    func setVerticalBarItemsEnabled(_ enabled: Bool) {
        guard isVerticalBarChromeApplied else { return }
        [menuBarItem, viewBarItem, searchBarItem].forEach { $0.isEnabled = enabled }
    }

    func refreshViewMenus() {
        viewButton.updateMenu(with: viewToggleMenuOptions())
        if isVerticalBarChromeApplied {
            viewBarItem.menu = viewToggleMenuOptions()
        }
    }
}

// MARK: - Menu Configuration
private extension DashboardViewController {
    func viewToggleMenuOptions() -> UIMenu {
        let cardTypeMenu = createCardTypeMenu()
        let cardActionMenu = createCardActionMenu()

        var menuItems: [UIMenuElement] = [cardTypeMenu, cardActionMenu]

        if dashboardSortingType == .manual {
            let resetSensorSortingOrderMenu = createResetSortingMenu()
            menuItems.append(resetSensorSortingOrderMenu)
        }

        return UIMenu(title: "", children: menuItems)
    }

    func createCardTypeMenu() -> UIMenu {
        let imageViewTypeAction = UIAction(title: RuuviLocalization.imageCards) { [weak self] _ in
            self?.handleDashboardTypeChange(.image)
        }

        let simpleViewTypeAction = UIAction(title: RuuviLocalization.simpleCards) { [weak self] _ in
            self?.handleDashboardTypeChange(.simple)
        }

        simpleViewTypeAction.state = dashboardType == .simple ? .on : .off
        imageViewTypeAction.state = dashboardType == .image ? .on : .off

        return UIMenu(
            title: RuuviLocalization.cardType,
            options: .displayInline,
            children: [imageViewTypeAction, simpleViewTypeAction]
        )
    }

    func createCardActionMenu() -> UIMenu {
        let openSensorViewAction = UIAction(title: RuuviLocalization.openSensorView) { [weak self] _ in
            self?.output.viewDidChangeDashboardTapAction(type: .card)
            self?.viewButton.updateMenu(with: self?.viewToggleMenuOptions())
        }

        let openHistoryViewAction = UIAction(title: RuuviLocalization.openHistoryView) { [weak self] _ in
            self?.output.viewDidChangeDashboardTapAction(type: .chart)
            self?.viewButton.updateMenu(with: self?.viewToggleMenuOptions())
        }

        openSensorViewAction.state = dashboardTapActionType == .card ? .on : .off
        openHistoryViewAction.state = dashboardTapActionType == .chart ? .on : .off

        return UIMenu(
            title: RuuviLocalization.cardAction,
            options: .displayInline,
            children: [openSensorViewAction, openHistoryViewAction]
        )
    }

    func createResetSortingMenu() -> UIMenu {
        let resetSensorSortingOrderAction = UIAction(title: RuuviLocalization.resetOrder) { [weak self] _ in
            self?.output.viewDidResetManualSorting()
        }
        resetSensorSortingOrderAction.state = .off

        return UIMenu(
            title: RuuviLocalization.ordering,
            options: .displayInline,
            children: [resetSensorSortingOrderAction]
        )
    }

    func handleDashboardTypeChange(_ type: DashboardType) {
        output.viewDidChangeDashboardType(dashboardType: type)
        viewButton.updateMenu(with: viewToggleMenuOptions())
    }
}

// MARK: - Context Menu Configuration
private extension DashboardViewController {
    func cardContextMenuOption(for indexPath: IndexPath) -> UIMenu {
        var actions = [
            createMainViewAction(for: indexPath),
            createHistoryViewAction(for: indexPath),
            createAlertsAction(for: indexPath),
            createSettingsAction(for: indexPath),
        ]

        if moveUpIsAvailable(at: indexPath) {
            actions.append(createMoveUpAction(for: indexPath))
        }

        if moveDownIsAvailable(at: indexPath) {
            actions.append(createMoveDownAction(for: indexPath))
        }

        actions.append(createRemoveAction(for: indexPath))

        return UIMenu(title: "", children: actions)
    }

    func createMainViewAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.mainView,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuMainView)
        ) { [weak self] _ in
            self?.handleContextMenuAction(at: indexPath) { snapshot in
                self?.output.viewDidTriggerOpenCardImageView(for: snapshot)
            }
        }
    }

    func createHistoryViewAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.historyView,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuHistoryView)
        ) { [weak self] _ in
            self?.handleContextMenuAction(at: indexPath) { snapshot in
                self?.output.viewDidTriggerChart(for: snapshot)
            }
        }
    }

    func createAlertsAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.TagSettings.Label.Alerts.text,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuAlerts)
        ) { [weak self] _ in
            self?.handleContextMenuAction(at: indexPath) { snapshot in
                self?.output.viewDidTriggerAlerts(for: snapshot)
            }
        }
    }

    func createSettingsAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.Settings.NavigationItem.title,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuSettings)
        ) { [weak self] _ in
            self?.handleContextMenuAction(at: indexPath) { snapshot in
                self?.output.viewDidTriggerSettings(for: snapshot)
            }
        }
    }

    func createMoveUpAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.moveUp,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuMoveUp)
        ) { [weak self] _ in
            self?.isContextMenuPresented = false
            self?.handleMoveUp(at: indexPath)
        }
    }

    func createMoveDownAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.moveDown,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuMoveDown)
        ) { [weak self] _ in
            self?.isContextMenuPresented = false
            self?.handleMoveDown(at: indexPath)
        }
    }

    func moveUpIsAvailable(at indexPath: IndexPath) -> Bool {
        return dataSource.snapshot().numberOfItems > 1 && indexPath.item > 0
    }

    func moveDownIsAvailable(at indexPath: IndexPath) -> Bool {
        return dataSource.snapshot().numberOfItems > 1 &&
            indexPath.item < dataSource.snapshot().numberOfItems - 1
    }

    func createRemoveAction(for indexPath: IndexPath) -> UIAction {
        return UIAction(
            title: RuuviLocalization.remove,
            image: dashboardMenuIcon(RuuviAsset.CardsMenu.dashboardMenuRemove)
        ) { [weak self] _ in
            self?.handleContextMenuAction(at: indexPath) { snapshot in
                self?.output.viewDidTriggerRemove(for: snapshot)
            }
        }
    }

    func dashboardMenuIcon(_ asset: ImageAsset) -> UIImage {
        return asset.image.withRenderingMode(.alwaysOriginal)
    }

    func handleContextMenuAction(at indexPath: IndexPath, action: (RuuviTagCardSnapshot) -> Void) {
        guard let snapshot = dataSource.itemIdentifier(for: indexPath) else { return }
        isContextMenuPresented = false
        action(snapshot)
    }

    func handleMoveUp(at indexPath: IndexPath) {
        guard let snapshot = dataSource.itemIdentifier(for: indexPath),
              let mac = snapshot.identifierData.mac?.mac else { return }

        let ids = snapshots.compactMap(\.identifierData.mac?.mac)
        let reordered = ids.movingUp(mac)
        output.viewDidReorderSensors(with: .manual, orderedIds: reordered)
        // Force refresh context menus after reordering
        DispatchQueue.main.async { [weak self] in
            self?.refreshContextMenus()
        }
    }

    func handleMoveDown(at indexPath: IndexPath) {
        guard let snapshot = dataSource.itemIdentifier(for: indexPath),
              let mac = snapshot.identifierData.mac?.mac else { return }

        let ids = snapshots.compactMap(\.identifierData.mac?.mac)
        let reordered = ids.movingDown(mac)
        output.viewDidReorderSensors(with: .manual, orderedIds: reordered)
        // Force refresh context menus after reordering
        DispatchQueue.main.async { [weak self] in
            self?.refreshContextMenus()
        }
    }
}

// MARK: - Banner Management
private extension DashboardViewController {
    func showNoSignInBannerIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            let applyConstraints = {
                self.dashboardSignInBannerView.alpha = self.shouldShowSignInBanner ? 1 : 0

                if self.shouldShowSignInBanner {
                    NSLayoutConstraint.deactivate([self.hideSignInBannerConstraint])
                    NSLayoutConstraint.activate([self.showSignInBannerConstraint])
                } else {
                    NSLayoutConstraint.deactivate([self.showSignInBannerConstraint])
                    NSLayoutConstraint.activate([self.hideSignInBannerConstraint])
                }
            }

            if self.shouldAnimate(true) {
                UIView.animate(withDuration: 0.3) {
                    applyConstraints()
                    self.view.layoutIfNeeded()
                }
            } else {
                UIView.performWithoutAnimation(applyConstraints)
            }
        }
    }
}

// MARK: - Constants
private extension DashboardViewController {
    enum Constants {
        enum CellIdentifiers {
            static let dashboardCell = "RuuviTagDashboardCell"
        }

        /// The widest a card gets before the grid adds a column. It keeps today's counts: 1 column
        /// on iPhone portrait, 2 on iPhone landscape and iPad portrait (iPad 13" portrait has
        /// ~500pt cards), 3 on iPad landscape (iPad 10.2" landscape would have ~525pt cards with 2).
        /// A 1024pt-wide iPad gets 2: that is iPad 12.9" portrait, and also 9.7"/mini 5 landscape.
        static let maximumCardWidth: CGFloat = 516
    }
}

// MARK: - Masonry Layout Delegate
extension DashboardViewController: MasonryReorderableLayoutDelegate {

    func collectionView(
        _ collectionView: UICollectionView,
        heightForItemAt indexPath: IndexPath
    ) -> CGFloat {
        let snapshot = dataSource.snapshot()
        let items = snapshot.itemIdentifiers(
            inSection: .main
        )
        guard indexPath.item < items.count,
              dashboardType != .none else {
            return 200
        }

        let cardSnapshot = items[indexPath.item]
        let numberOfColumns = self.numberOfColumns(
            in: collectionView
        )
        let columnSpacing = self.columnSpacing(
            in: collectionView
        )
        let sectionInsets = self.sectionInsets(
            in: collectionView
        )

        let totalSpacing = columnSpacing * CGFloat(
            numberOfColumns - 1
        )
        let availableWidth = collectionView.bounds.width - sectionInsets.left - sectionInsets.right - totalSpacing
        let itemWidth = availableWidth / CGFloat(
            numberOfColumns
        )

        return heightCache
            .height(
            for: cardSnapshot,
            width: itemWidth,
            displayType: dashboardType,
            numberOfColumns: numberOfColumns
        )
    }

    /// The fewest columns (1 to 3) whose cards are at most `Constants.maximumCardWidth` wide, from
    /// the width the grid really has. The layout asks again on every bounds-size change.
    func numberOfColumns(in collectionView: UICollectionView) -> Int {
        let sectionInsets = self.sectionInsets(in: collectionView)
        return RuuviGridFit.columns(
            in: collectionView.bounds.width,
            counts: [1, 2, 3],
            spacing: columnSpacing(in: collectionView),
            padding: { _ in sectionInsets.left + sectionInsets.right },
            maximumColumnWidth: Constants.maximumCardWidth
        )
    }

    func columnSpacing(in collectionView: UICollectionView) -> CGFloat {
        return 8
    }

    func sectionInsets(in collectionView: UICollectionView) -> UIEdgeInsets {
        return UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    }

    // MARK: - Drag Callbacks
    func collectionView(
        _ collectionView: UICollectionView,
        layout: MasonryReorderableLayout,
        willBeginDraggingItemAt indexPath: IndexPath
    ) {
        isDragSessionInProgress = true
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout: MasonryReorderableLayout,
        didBeginDraggingItemAt indexPath: IndexPath
    ) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout: MasonryReorderableLayout,
        didEndDraggingItemTo indexPath: IndexPath
    ) {
        // Get the current order directly from the data source
        let currentSnapshot = dataSource.snapshot()
        let currentItems = currentSnapshot.itemIdentifiers(inSection: .main)
        let newMacIds = currentItems.compactMap { $0.identifierData.mac?.value }
        let previousMacIds = snapshots.compactMap { $0.identifierData.mac?.value }

        guard !newMacIds.isEmpty && !previousMacIds.isEmpty else {
            return
        }

        guard Set(newMacIds) == Set(previousMacIds) else {
            return
        }

        guard newMacIds != previousMacIds else {
            return
        }

        output.viewDidReorderSensors(with: .manual, orderedIds: newMacIds)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        // Force refresh context menus after reordering
        DispatchQueue.main.async { [weak self] in
            self?.refreshContextMenus()
            self?.isDragSessionInProgress = false
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        at fromIndexPath: IndexPath,
        didMoveTo toIndexPath: IndexPath,
        currentSnapshots: [RuuviTagCardSnapshot]
    ) {
        currentSnapshotIdentifiers = currentSnapshots
    }

    private func refreshContextMenus() {
        // Force reload visible cells to update context menus
        let visibleIndexPaths = collectionView.indexPathsForVisibleItems
        for indexPath in visibleIndexPaths {
            if let cell = collectionView.cellForItem(at: indexPath) as? DashboardCell {
                cell.setMenu(cardContextMenuOption(for: indexPath))
            }
        }
    }
}

// MARK: - UIGestureRecognizerDelegate
extension DashboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        return true
    }
}

// MARK: - UICollectionViewDelegate
extension DashboardViewController: UICollectionViewDelegate {
    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if let cell = cell as? DashboardCell {
            cell.refreshAlertStateIfNeeded()
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let snapshot = dataSource.itemIdentifier(for: indexPath) else { return }
        output.viewDidTriggerDashboardCard(for: snapshot)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        perform(
            #selector(UIScrollViewDelegate.scrollViewDidEndScrollingAnimation),
            with: nil,
            afterDelay: 0.3
        )

        if scrollView.isDragging {
            measurementWarningPresenter.dismiss()
            refresher.fadeIn()
            isListRefreshable = false
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        isListRefreshable = true
    }
}

// MARK: - NewDashboardViewInput
extension DashboardViewController: NewDashboardViewInput {
    func localize() {
        // No-op for now
    }

    func updateSnapshots(
        _ snapshots: [RuuviTagCardSnapshot],
        withAnimation: Bool
    ) {
        self.snapshots = snapshots
        showNoSensorsAddedMessage(show: snapshots.isEmpty)
        updateData(with: displayedSnapshots, animated: withAnimation)
    }

    func updateSnapshot(
        from snapshot: RuuviTagCardSnapshot,
        invalidateLayout: Bool
    ) {
        if let snapshotIndex = snapshots.firstIndex(where: { $0.id == snapshot.id }) {
            snapshots[snapshotIndex] = snapshot
        }
        updateSnapshot(redrawLayout: invalidateLayout, animated: true)
    }

    func showBluetoothDisabled(userDeclined: Bool) {
        // The simulator has no Bluetooth: don't show this alert on every launch there.
        guard !UIDevice.isSimulator else { return }
        let title = RuuviLocalization.Cards.BluetoothDisabledAlert.title
        let message = RuuviLocalization.Cards.BluetoothDisabledAlert.message
        let alertVC = UIAlertController(title: title, message: message, preferredStyle: .alert)

        alertVC.addAction(UIAlertAction(
            title: RuuviLocalization.PermissionPresenter.settings,
            style: .default,
            handler: { _ in
                let urlString = userDeclined ?
                    UIApplication.openSettingsURLString : "App-prefs:Bluetooth"
                guard let url = URL(string: urlString),
                      UIApplication.shared.canOpenURL(url) else { return }
                UIApplication.shared.open(url)
            }
        ))

        alertVC.addAction(UIAlertAction(
            title: RuuviLocalization.ok,
            style: .cancel,
            handler: nil
        ))

        present(alertVC, animated: true)
    }

    func showNoSensorsAddedMessage(show: Bool) {
        noSensorView.updateView(userSignedIn: isAuthorized)
        noSensorView.isHidden = !show
        collectionView.isHidden = show
    }

    func showKeepConnectionDialogChart(for snapshot: RuuviTagCardSnapshot) {
        showKeepConnectionDialog(
            for: snapshot,
            onDismiss: { [weak self] in
                self?.output.viewDidDismissKeepConnectionDialogChart(for: snapshot)
            },
            onKeep: { [weak self] in
                self?.output.viewDidConfirmToKeepConnectionChart(to: snapshot)
            }
        )
    }

    func showKeepConnectionDialogSettings(
        for snapshot: RuuviTagCardSnapshot,
        newlyAddedSensor: Bool
    ) {
        showKeepConnectionDialog(
            for: snapshot,
            onDismiss: { [weak self] in
                self?.output
                    .viewDidDismissKeepConnectionDialogSettings(
                        for: snapshot,
                        newlyAddedSensor: newlyAddedSensor
                    )
            },
            onKeep: { [weak self] in
                self?.output
                    .viewDidConfirmToKeepConnectionSettings(
                        to: snapshot,
                        newlyAddedSensor: newlyAddedSensor
                    )
            }
        )
    }

    private func showKeepConnectionDialog(
        for snapshot: RuuviTagCardSnapshot,
        onDismiss: @escaping () -> Void,
        onKeep: @escaping () -> Void
    ) {
        let message = RuuviLocalization.Cards.KeepConnectionDialog.message
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)

        let dismissTitle = RuuviLocalization.Cards.KeepConnectionDialog.Dismiss.title
        alert.addAction(UIAlertAction(title: dismissTitle, style: .cancel) { _ in
            onDismiss()
        })

        let keepTitle = RuuviLocalization.Cards.KeepConnectionDialog.KeepConnection.title
        alert.addAction(UIAlertAction(title: keepTitle, style: .default) { _ in
            onKeep()
        })

        present(alert, animated: true)
    }

    func showAlreadyLoggedInAlert(with email: String) {
        let message = RuuviLocalization.Cards.Alert.AlreadyLoggedIn.message(email)
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: RuuviLocalization.ok, style: .cancel, handler: nil))
        present(alert, animated: true)
    }

    func showSensorSortingResetConfirmationDialog() {
        let message = RuuviLocalization.resetOrderConfirmation
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)

        let cancelAction = UIAlertAction(title: RuuviLocalization.cancel, style: .cancel, handler: nil)
        alert.addAction(cancelAction)

        let confirmAction = UIAlertAction(title: RuuviLocalization.confirm, style: .default) { [weak self] _ in
            self?.output.viewDidReorderSensors(with: .alphabetical, orderedIds: [])
        }
        alert.addAction(confirmAction)

        present(alert, animated: true)
    }
}

// MARK: - RuuviTagDashboardCellDelegate
extension DashboardViewController: DashboardCellDelegate {
    func didTapMeasurementWarning(for snapshot: RuuviTagCardSnapshot) {
        guard !isDragSessionInProgress, !isContextMenuPresented,
              snapshot.isOutdated else { return }
        measurementWarningPresenter.show(for: snapshot.id, in: view)
    }

    func didReceiveFreshMeasurements(for snapshot: RuuviTagCardSnapshot) {
        measurementWarningPresenter.dismiss(for: snapshot.id)
    }

    func didTapAlertButton(for snapshot: RuuviTagCardSnapshot) {
        output.viewDidTriggerAlerts(for: snapshot)
    }

    func didChangeMoreButtonMenuPresentationState(
        for snapshot: RuuviTagCardSnapshot,
        isPresented: Bool
    ) {
        isContextMenuPresented = isPresented
    }
}

// MARK: - NoSensorViewDelegate
extension DashboardViewController: NoSensorViewDelegate {
    func didTapSignInButton(sender: NoSensorView) {
        output.viewDidTriggerSignIn()
    }

    func didTapAddSensorButton(sender: NoSensorView) {
        output.viewDidTriggerAddSensors()
    }

    func didTapBuySensorButton(sender: NoSensorView) {
        output.viewDidTriggerBuySensors()
    }
}

// MARK: - UITextFieldDelegate
extension DashboardViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == searchTextField {
            textField.resignFirstResponder()
        }
        return true
    }
}

// MARK: - DashboardSignInBannerViewDelegate
extension DashboardViewController: DashboardSignInBannerViewDelegate {
    func didTapCloseButton(sender: DashboardSignInBannerView) {
        output.viewDidHideSignInBanner()
    }

    func didTapSignInButton(sender: DashboardSignInBannerView) {
        output.viewDidTriggerSignIn()
    }
}
// swiftlint:enable file_length
