# DCLEX protocol

## Getting Started
You can install primedelta-protocol in your project using forge:
```
forge install PrimeDeltaCorp/primedelta-protocol
```

To use DCLEX pools in your contract you need to make your contract implement the `IDclexSwapCallback` interface. Its `dclexSwapCallback` should be able to pay swap input tokens to the pool. Always verify that a payment request comes from the expected DCLEX pool, and cap the amount you pay.

```solidity
import {IDclexSwapCallback} from "src/IDclexSwapCallback.sol";
import {DclexPool} from "src/DclexPool.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

contract MyContract is IDclexSwapCallback {
    using SafeERC20 for IERC20;

    error NotDclexPool();
    error InputTooHigh();
    DclexPool immutable pool;

    constructor(DclexPool _pool) {
        pool = _pool;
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

    function doSomeSwap(address recipient, uint256 maxStablecoinIn) external {
        pool.swapExactOutput(
            true, 1 ether, recipient, abi.encode(maxStablecoinIn), new bytes[](0)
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

