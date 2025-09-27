
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title PyUSD Lending Pool Protocol
 * @notice A decentralized lending protocol for PYUSD stablecoin with collateralized borrowing
 * @dev This contract implements a peer-to-pool lending model where:
 * - Lenders provide liquidity and earn fixed APY
 * - Borrowers can borrow against overcollateralized positions
 * - Liquidations protect the protocol from bad debt
 *
 * PROTOCOL FLOW:
 * 1. Users deposit collateral before borrowing
 * 2. Lenders provide liquidity to earn interest
 * 3. Borrowers take loans against their collateral (150% ratio required)
 * 4. Loans accrue interest at 5% APY
 * 5. Undercollateralized positions can be liquidated (below 120%)
 * 6. Lenders withdraw principal + interest after lock period
 */

// Minimal ERC20 interface for PYUSD token interaction
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) external returns (bool);

    function balanceOf(address account) external view returns (uint256);

    function approve(address spender, uint256 amount) external returns (bool);
}

contract PyUSDLendingPool {
    // ============ State Variables ============

    // PYUSD token contract (Sepolia: 0xCaC524BcA292aaade2DF8A05cC58F0a65B1B3bB9)
    IERC20 public immutable pyusd;

    // ============ Protocol Constants ============

    // Interest rate: 500 basis points = 5% annual percentage yield
    uint256 public constant APY = 500;

    // Borrowing requires 150% collateral (e.g., $150 collateral for $100 loan)
    uint256 public constant COLLATERAL_RATIO = 150;

    // Liquidation triggers when collateral drops below 120% of debt
    uint256 public constant LIQUIDATION_THRESHOLD = 120;

    // Liquidators receive 5% bonus for liquidating undercollateralized positions
    uint256 public constant LIQUIDATION_BONUS = 500;

    // Loan duration limits: minimum 7 days, maximum 365 days
    uint256 public constant MIN_LOAN_DURATION = 7 days;
    uint256 public constant MAX_LOAN_DURATION = 365 days;

    // Basis points denominator for percentage calculations (100% = 10000 basis points)
    uint256 public constant BASIS_POINTS = 10000;

    // ============ Data Structures ============

    /**
     * @dev Tracks individual borrow positions
     * @param amount Principal amount borrowed
     * @param borrowedAt Timestamp when loan was initiated
     * @param duration Loan term selected by borrower
     * @param repayDate Timestamp when loan must be repaid
     * @param lockedCollateral Amount of collateral locked for this loan
     * @param active Whether loan is still outstanding
     */
    struct BorrowRecord {
        uint256 amount;
        uint256 borrowedAt;
        uint256 duration;
        uint256 repayDate;
        uint256 lockedCollateral;
        bool active;
    }

    /**
     * @dev Tracks individual lending positions
     * @param amount Principal amount lent
     * @param createdAt Timestamp when lending position was created
     * @param duration Lock period for the lent funds
     * @param approxReturns Expected returns based on APY and duration
     * @param active Whether position is still active (not withdrawn)
     */
    struct LendRecord {
        uint256 amount;
        uint256 createdAt;
        uint256 duration;
        uint256 approxReturns;
        bool active;
    }

    /**
     * @dev Tracks collateral deposits
     * @param amount Amount of collateral deposited
     * @param dateOfDeposit Timestamp of deposit
     */
    struct CollateralRecord {
        uint256 amount;
        uint256 dateOfDeposit;
    }

    // ============ Storage Mappings ============

    // User address => Array of their borrow positions
    mapping(address => BorrowRecord[]) public borrowRecords;

    // User address => Array of their lending positions
    mapping(address => LendRecord[]) public lendRecords;

    // User address => Array of their collateral deposits
    mapping(address => CollateralRecord[]) public collateralRecords;

    // User address => Total collateral deposited
    mapping(address => uint256) public totalCollateral;

    // User address => Collateral currently locked in loans
    mapping(address => uint256) public totalLockedCollateral;

    // ============ Protocol State ============

    // Total PYUSD available for borrowing
    uint256 public totalPoolLiquidity;

    // Total PYUSD currently borrowed
    uint256 public totalBorrowed;

    // ============ Events ============

    event Borrowed(
        address indexed borrower,
        uint256 amount,
        uint256 collateralLocked,
        uint256 duration
    );
    event Lent(
        address indexed lender,
        uint256 amount,
        uint256 expectedReturns,
        uint256 duration
    );
    event CollateralDeposited(address indexed user, uint256 amount);
    event LoanRepaid(
        address indexed borrower,
        uint256 borrowIndex,
        uint256 amount
    );
    event CollateralWithdrawn(address indexed user, uint256 amount);
    event LiquidityWithdrawn(
        address indexed lender,
        uint256 lendIndex,
        uint256 amount
    );
    event Liquidated(
        address indexed borrower,
        uint256 borrowIndex,
        address indexed liquidator,
        uint256 debtPaid,
        uint256 collateralSeized
    );

    // ============ Constructor ============

    /**
     * @notice Initialize the lending pool with PYUSD token address
     * @param _pyusd Address of the PYUSD token contract
     */
    constructor(address _pyusd) {
        pyusd = IERC20(_pyusd);
    }

    // ============ Core Functions ============

    /**
     * @notice Borrow PYUSD against deposited collateral
     * @dev Requires 150% collateralization ratio
     * @param borrower Address receiving the borrowed funds
     * @param amount Amount of PYUSD to borrow
     * @param duration Loan duration in seconds (7-365 days)
     *
     * Flow:
     * 1. Validate amount and duration
     * 2. Check pool has sufficient liquidity
     * 3. Calculate required collateral (150% of loan amount)
     * 4. Verify user has enough unlocked collateral
     * 5. Lock collateral and update pool state
     * 6. Transfer PYUSD to borrower
     */
    function borrow(
        address borrower,
        uint256 amount,
        uint256 duration
    ) external {
        require(amount > 0, "Amount must be greater than 0");
        require(
            duration >= MIN_LOAN_DURATION && duration <= MAX_LOAN_DURATION,
            "Invalid loan duration"
        );
        require(totalPoolLiquidity >= amount, "Insufficient pool liquidity");

        // Calculate 150% collateral requirement
        uint256 requiredCollateral = (amount * COLLATERAL_RATIO) / 100;
        uint256 availableCollateral = totalCollateral[borrower] -
            totalLockedCollateral[borrower];
        require(
            availableCollateral >= requiredCollateral,
            "Insufficient collateral"
        );

        // Lock collateral and update pool state
        totalLockedCollateral[borrower] += requiredCollateral;
        totalPoolLiquidity -= amount;
        totalBorrowed += amount;

        // Create borrow record
        borrowRecords[borrower].push(
            BorrowRecord({
                amount: amount,
                borrowedAt: block.timestamp,
                duration: duration,
                repayDate: block.timestamp + duration,
                lockedCollateral: requiredCollateral,
                active: true
            })
        );

        // Transfer borrowed funds to user
        require(pyusd.transfer(borrower, amount), "Transfer failed");

        emit Borrowed(borrower, amount, requiredCollateral, duration);
    }

    /**
     * @notice Provide liquidity to earn interest
     * @dev Funds are locked for specified duration
     * @param lender Address providing the liquidity
     * @param amount Amount of PYUSD to lend
     * @param duration Lock period for funds (7-365 days)
     *
     * Flow:
     * 1. Validate amount and duration
     * 2. Transfer PYUSD from lender to pool
     * 3. Calculate expected returns based on APY
     * 4. Create lending record
     * 5. Update pool liquidity
     */
    function lend(address lender, uint256 amount, uint256 duration) external {
        require(amount > 0, "Amount must be greater than 0");
        require(
            duration >= MIN_LOAN_DURATION && duration <= MAX_LOAN_DURATION,
            "Invalid loan duration"
        );

        // Transfer funds from lender to pool
        require(
            pyusd.transferFrom(lender, address(this), amount),
            "Transfer failed"
        );

        // Calculate returns: principal * APY * duration / (10000 * 365 days)
        uint256 expectedReturns = calculateReturns(amount, APY, duration);

        // Update pool liquidity
        totalPoolLiquidity += amount;

        // Create lending record
        lendRecords[lender].push(
            LendRecord({
                amount: amount,
                createdAt: block.timestamp,
                duration: duration,
                approxReturns: expectedReturns,
                active: true
            })
        );

        emit Lent(lender, amount, expectedReturns, duration);
    }

    /**
     * @notice Deposit collateral for borrowing
     * @dev Collateral must be deposited before borrowing
     * @param user Address depositing collateral
     * @param amount Amount of PYUSD to deposit as collateral
     *
     * Flow:
     * 1. Validate amount
     * 2. Transfer PYUSD from user to pool
     * 3. Update user's collateral balance
     * 4. Record deposit details
     */
    function collateral(address user, uint256 amount) external {
        require(amount > 0, "Amount must be greater than 0");

        // Transfer collateral to pool
        require(
            pyusd.transferFrom(user, address(this), amount),
            "Transfer failed"
        );

        // Update collateral tracking
        totalCollateral[user] += amount;

        // Record deposit
        collateralRecords[user].push(
            CollateralRecord({amount: amount, dateOfDeposit: block.timestamp})
        );

        emit CollateralDeposited(user, amount);
    }

    /**
     * @notice Repay an outstanding loan
     * @dev Repays principal plus accrued interest
     * @param borrowIndex Index of the loan to repay in user's borrow array
     *
     * Flow:
     * 1. Validate loan exists and is active
     * 2. Calculate total repayment (principal + interest)
     * 3. Transfer repayment from borrower
     * 4. Unlock collateral
     * 5. Update pool state and mark loan as repaid
     */
    function repayLoan(uint256 borrowIndex) external {
        require(
            borrowIndex < borrowRecords[msg.sender].length,
            "Invalid borrow index"
        );
        BorrowRecord storage record = borrowRecords[msg.sender][borrowIndex];
        require(record.active, "Loan already repaid");

        // Calculate interest based on actual time elapsed
        uint256 interest = calculateInterest(record.amount, record.borrowedAt);
        uint256 totalRepayment = record.amount + interest;

        // Transfer repayment from borrower
        require(
            pyusd.transferFrom(msg.sender, address(this), totalRepayment),
            "Repayment failed"
        );

        // Unlock collateral and update pool state
        totalLockedCollateral[msg.sender] -= record.lockedCollateral;
        totalPoolLiquidity += totalRepayment;
        totalBorrowed -= record.amount;
        record.active = false;

        emit LoanRepaid(msg.sender, borrowIndex, totalRepayment);
    }

    /**
     * @notice Withdraw unlocked collateral
     * @dev Can only withdraw collateral not locked in active loans
     * @param amount Amount of collateral to withdraw
     */
    function withdrawCollateral(uint256 amount) external {
        uint256 availableCollateral = totalCollateral[msg.sender] -
            totalLockedCollateral[msg.sender];
        require(
            availableCollateral >= amount,
            "Insufficient available collateral"
        );

        // Update collateral balance and transfer
        totalCollateral[msg.sender] -= amount;
        require(pyusd.transfer(msg.sender, amount), "Transfer failed");

        emit CollateralWithdrawn(msg.sender, amount);
    }

    /**
     * @notice Withdraw lent funds after lock period
     * @dev Withdraws principal plus earned interest
     * @param lendIndex Index of the lending position to withdraw
     *
     * Flow:
     * 1. Validate lending position exists and is active
     * 2. Check lock period has ended
     * 3. Calculate total withdrawal (principal + returns)
     * 4. Transfer funds to lender
     * 5. Mark position as withdrawn
     */
    function withdrawLiquidity(uint256 lendIndex) external {
        require(
            lendIndex < lendRecords[msg.sender].length,
            "Invalid lend index"
        );
        LendRecord storage record = lendRecords[msg.sender][lendIndex];
        require(record.active, "Already withdrawn");
        require(
            block.timestamp >= record.createdAt + record.duration,
            "Lock period not ended"
        );

        // Calculate total withdrawal amount
        uint256 withdrawAmount = record.amount + record.approxReturns;
        require(
            totalPoolLiquidity >= withdrawAmount,
            "Insufficient pool liquidity"
        );

        // Update pool state and transfer funds
        totalPoolLiquidity -= withdrawAmount;
        record.active = false;

        require(pyusd.transfer(msg.sender, withdrawAmount), "Transfer failed");

        emit LiquidityWithdrawn(msg.sender, lendIndex, withdrawAmount);
    }

    // ============ Liquidation Functions ============

    /**
     * @notice Liquidate an undercollateralized position
     * @dev Anyone can liquidate if collateral ratio < 120%
     * @param borrower Address of the borrower to liquidate
     * @param borrowIndex Index of the loan to liquidate
     *
     * Liquidation Flow:
     * 1. Verify loan is active and undercollateralized
     * 2. Liquidator pays off the full debt
     * 3. Liquidator receives collateral + 5% bonus
     * 4. Update all balances and close loan
     *
     * Example:
     * - Original loan: $100 with $150 collateral (150% ratio)
     * - Debt grows to $110 with interest
     * - Collateral ratio: $150/$110 = 136% (still safe)
     * - If debt reaches $125: $150/$125 = 120% (liquidation threshold)
     * - Liquidator pays $125, receives $131.25 in collateral (5% bonus)
     */
    function liquidate(address borrower, uint256 borrowIndex) external {
        require(
            borrowIndex < borrowRecords[borrower].length,
            "Invalid borrow index"
        );
        BorrowRecord storage record = borrowRecords[borrower][borrowIndex];
        require(record.active, "Loan not active");

        // Calculate current debt with interest
        uint256 currentDebt = record.amount +
            calculateInterest(record.amount, record.borrowedAt);
        uint256 collateralValue = record.lockedCollateral;
        uint256 collateralRatio = (collateralValue * 100) / currentDebt;

        // Check if position is liquidatable (ratio < 120%)
        require(
            collateralRatio < LIQUIDATION_THRESHOLD,
            "Position not liquidatable"
        );

        // Calculate liquidation bonus (5% of debt)
        uint256 liquidationBonus = (currentDebt * LIQUIDATION_BONUS) /
            BASIS_POINTS;
        uint256 totalCollateralToSeize = currentDebt + liquidationBonus;

        // Cap seizure at available collateral
        if (totalCollateralToSeize > collateralValue) {
            totalCollateralToSeize = collateralValue;
        }

        // Liquidator pays the debt
        require(
            pyusd.transferFrom(msg.sender, address(this), currentDebt),
            "Liquidation payment failed"
        );

        // Update balances
        totalLockedCollateral[borrower] -= record.lockedCollateral;
        totalCollateral[borrower] -= totalCollateralToSeize;
        totalPoolLiquidity += currentDebt;
        totalBorrowed -= record.amount;
        record.active = false;

        // Transfer collateral + bonus to liquidator
        require(
            pyusd.transfer(msg.sender, totalCollateralToSeize),
            "Collateral transfer failed"
        );

        emit Liquidated(
            borrower,
            borrowIndex,
            msg.sender,
            currentDebt,
            totalCollateralToSeize
        );
    }

    /**
     * @notice Check if a position can be liquidated
     * @param borrower Address of the borrower
     * @param borrowIndex Index of the loan to check
     * @return isLiquidatable Whether position can be liquidated
     * @return ratio Current collateral ratio (percentage)
     */
    function isLiquidatable(
        address borrower,
        uint256 borrowIndex
    ) external view returns (bool, uint256) {
        if (borrowIndex >= borrowRecords[borrower].length) return (false, 0);

        BorrowRecord memory record = borrowRecords[borrower][borrowIndex];
        if (!record.active) return (false, 0);

        // Calculate current collateral ratio
        uint256 currentDebt = record.amount +
            calculateInterest(record.amount, record.borrowedAt);
        uint256 collateralValue = record.lockedCollateral;
        uint256 collateralRatio = (collateralValue * 100) / currentDebt;

        return (collateralRatio < LIQUIDATION_THRESHOLD, collateralRatio);
    }

    // ============ View Functions ============

    /**
     * @notice View all lending and borrowing records for a user
     * @param user Address to query
     * @return lends Array of user's lending positions
     * @return borrows Array of user's borrowing positions
     */
    function view_records(
        address user
    )
        external
        view
        returns (LendRecord[] memory lends, BorrowRecord[] memory borrows)
    {
        return (lendRecords[user], borrowRecords[user]);
    }

    /**
     * @notice View collateral details for a user
     * @param user Address to query
     * @return totalCollateralAmount Total collateral deposited
     * @return totalLocked Collateral locked in active loans
     * @return records Array of collateral deposit records
     */
    function view_collateral_records(
        address user
    )
        external
        view
        returns (
            uint256 totalCollateralAmount,
            uint256 totalLocked,
            CollateralRecord[] memory records
        )
    {
        return (
            totalCollateral[user],
            totalLockedCollateral[user],
            collateralRecords[user]
        );
    }

    /**
     * @notice Get current pool statistics
     * @return liquidity Available PYUSD for borrowing
     * @return borrowed Total PYUSD currently borrowed
     * @return utilizationRate Pool utilization percentage (basis points)
     */
    function getPoolStatus()
        external
        view
        returns (uint256 liquidity, uint256 borrowed, uint256 utilizationRate)
    {
        liquidity = totalPoolLiquidity;
        borrowed = totalBorrowed;
        // Utilization = borrowed / (liquidity + borrowed) * 10000
        if (liquidity + borrowed > 0) {
            utilizationRate =
                (borrowed * BASIS_POINTS) /
                (liquidity + borrowed);
        }
    }

    /**
     * @notice Calculate maximum borrowing capacity for a user
     * @param user Address to check
     * @return Maximum PYUSD that can be borrowed with available collateral
     */
    function getUserBorrowCapacity(
        address user
    ) external view returns (uint256) {
        uint256 availableCollateral = totalCollateral[user] -
            totalLockedCollateral[user];
        // Capacity = available collateral / 1.5 (for 150% ratio)
        return (availableCollateral * 100) / COLLATERAL_RATIO;
    }

    // ============ Internal Helper Functions ============

    /**
     * @notice Calculate returns based on APY and duration
     * @param principal Base amount
     * @param apy Annual percentage yield in basis points
     * @param duration Time period in seconds
     * @return Interest amount to be earned/paid
     */
    function calculateReturns(
        uint256 principal,
        uint256 apy,
        uint256 duration
    ) private pure returns (uint256) {
        // Returns = principal * APY * duration / (10000 * 365 days)
        return (principal * apy * duration) / (BASIS_POINTS * 365 days);
    }

    /**
     * @notice Calculate accrued interest on a loan
     * @param principal Original loan amount
     * @param borrowedAt Timestamp when loan started
     * @return Interest accrued since loan origination
     */
    function calculateInterest(
        uint256 principal,
        uint256 borrowedAt
    ) private view returns (uint256) {
        uint256 duration = block.timestamp - borrowedAt;
        return calculateReturns(principal, APY, duration);
    }
}
