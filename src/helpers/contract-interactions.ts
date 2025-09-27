import { CollateralRecords, Records } from "../interfaces/contract";

// VIEW FUNCTION

// 1. View Function -> Relates to view_records
export const getRecords = async (address: string): Promise<Records> => {
  try {
    // FUNCTION LOGIC
    return { lendRecords: [], borrowRecords: [] };
  } catch (err) {
    // FUNCTION LOGIC
    return { lendRecords: [], borrowRecords: [] };
  }
};

// 2. View Collateral -> Relates to view_collateral_records
export const getCollateralRecords = async (
  address: string
): Promise<CollateralRecords> => {
  try {
    // FUNCTION LOGIC

    return {
      totalCollateralAmount: 0,
      totalLocked: 0,
      collateralRecords: [],
    };
  } catch (err) {
    return {
      totalCollateralAmount: 0,
      totalLocked: 0,
      collateralRecords: [],
    };
  }
};

// PAYABLE FUNCTIONS

// 3. Deposit Collateral
const depositCollateral = async (address: string) => {
  try {
  } catch (err) {}
};

// 4. Borrow Funds
const borrowFunds = async (address: string) => {
  try {
  } catch (err) {}
};

// 5. Lend Funds
const lendFunds = async (address: string) => {
  try {
  } catch (err) {}
};
