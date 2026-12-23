// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Call} from "src/types/Call.sol";

/// @dev Array of calls scoped to a chain Id. Governance passes an array of
///      them to SenderHub, which sends each one in a multichain message.
struct MultichainAction {
    uint256 chainId;
    Call[] calls;
}
