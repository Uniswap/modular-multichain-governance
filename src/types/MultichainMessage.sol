// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.37;

import {Call} from "src/types/Call.sol";

/// @dev Message SenderHub sends through a bridge, carrying the calls for the ReceiverHub to make.
/// @param chainId EIP-155 chain Id of the chain the message targets.
/// @param receiverHub Receiver Hub the message targets.
/// @param deadline Last timestamp at which the Receiver Hub makes the calls.
/// @param calls Calls for the Receiver Hub to make.
struct MultichainMessage {
    uint256 chainId;
    address receiverHub;
    uint256 deadline;
    Call[] calls;
}
