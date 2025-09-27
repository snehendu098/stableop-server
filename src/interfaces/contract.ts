export interface BorrowRecord {
  borrowedAt: number;
  duration: number;
  repayDate: number;
  lockedCollateral: number;
  active: boolean;
}

export interface LendRecord {
  amount: number;
  createdAt: number;
  duration: number;
  approxReturns: number;
  active: boolean;
}

export interface Records {
  borrowRecords: BorrowRecord[];
  lendRecords: LendRecord[];
}

export interface CollateralRecord {
  amount: number;
  dateOfDeposit: number;
}

export interface CollateralRecords {
  totalCollateralAmount: number;
  totalLocked: number;
  collateralRecords: CollateralRecord[];
}
