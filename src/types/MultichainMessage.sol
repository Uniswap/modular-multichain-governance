// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Call} from "src/types/Call.sol";

/// @dev Message SenderHub sends through a bridge, carrying the calls for the ReceiverHub to make.
struct MultichainMessage {
    Call[] calls;
}
