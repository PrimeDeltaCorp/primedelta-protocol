# DCLEX protocol

## Getting Started
You can install primedelta-protocol in your project using forge:
```
forge install PrimeDeltaCorp/primedelta-protocol
```
Its `lib/dclex-blockchain` submodule (https://github.com/PrimeDeltaCorp/blockchain) is private, so `forge install` needs read access to the PrimeDeltaCorp GitHub organization.

Add remappings, for example in `remappings.txt`:
```
primedelta-protocol/=lib/primedelta-protocol/src/
@openzeppelin/contracts/=lib/primedelta-protocol/lib/openzeppelin-contracts/contracts/
```

Most integrators should call `DclexRouter` (primedelta-periphery, https://github.com/PrimeDeltaCorp/primedelta-periphery); implement the callback only for direct pool access.

To use DCLEX pools in your contract you need to make your contract implement the `IDclexSwapCallback` interface. Its `dclexSwapCallback` should be able to pay swap input tokens to the pool. Always verify that a payment request comes from the expected DCLEX pool, and cap the amount you pay.

In the example below, call `doSomeSwap` with `msg.value` equal to the oracle fee exactly: the pool refunds any excess to the contract, which has no `receive()`, so the swap would revert.

```solidity
import {IDclexSwapCallback} from "primedelta-protocol/IDclexSwapCallback.sol";
import {DclexPool} from "primedelta-protocol/DclexPool.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract MyContract is IDclexSwapCallback {
    using SafeERC20 for IERC20;

    error NotOwner();
    error NotDclexPool();
    error InputTooHigh();
    DclexPool immutable pool;
    address immutable owner;

    constructor(DclexPool _pool) {
        pool = _pool;
        owner = msg.sender;
    }

    function dclexSwapCallback(
        address token,
        uint256 amount,
        bytes calldata callbackData
    ) external {
        if (msg.sender != address(pool)) {
            revert NotDclexPool();
        }
        if (amount > abi.decode(callbackData, (uint256))) {
            revert InputTooHigh();
        }
        IERC20(token).safeTransfer(msg.sender, amount);
    }

    function doSomeSwap(
        address recipient,
        uint256 maxStablecoinIn,
        bytes[] calldata priceUpdateData
    ) external payable {
        if (msg.sender != owner) {
            revert NotOwner();
        }
        pool.swapExactOutput{value: msg.value}(
            true, 1 ether, recipient, abi.encode(maxStablecoinIn), priceUpdateData
        );
    }
}
```

## Test
You can run the full test suite using forge:
```
forge test
```

## License
DCLEX protocol is licensed under the Business Source License 1.1 (`BUSL-1.1`)

