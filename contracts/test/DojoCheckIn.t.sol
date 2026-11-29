// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/checkin/DojoCheckIn.sol";

interface Vm {
    function warp(uint256) external;
    function prank(address) external;
}

/// Run: forge test --match-path test/DojoCheckIn.t.sol --fuzz-runs 777
contract DojoCheckInTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    DojoCheckIn internal c;
    uint256 internal constant T0 = 1_800_000_000; // a fixed modern timestamp, far from day 0

    function setUp() public {
        c = new DojoCheckIn();
        vm.warp(T0);
    }

    function _checkIn(address who, uint8 v) internal returns (bool ok) {
        vm.prank(who);
        (ok, ) = address(c).call(abi.encodeWithSelector(DojoCheckIn.checkIn.selector, v));
    }

    function _rec(address who) internal view returns (uint32 lastDay, uint32 streak, uint32 longest, uint32 total, bool todayDone) {
        return c.recordOf(who);
    }

    function testFuzz_firstCheckInAndVirtueRange(address who, uint8 v) public {
        if (who == address(0)) return;
        bool ok = _checkIn(who, v);
        if (v >= 8) {
            require(!ok, "virtue >= 8 must revert");
            (, , , uint32 t, ) = _rec(who);
            require(t == 0, "nothing recorded");
            return;
        }
        require(ok, "valid first check-in");
        (uint32 lastDay, uint32 streak, uint32 longest, uint32 total, bool todayDone) = _rec(who);
        require(lastDay == c.today() && streak == 1 && longest == 1 && total == 1 && todayDone, "first record");
    }

    function testFuzz_onlyOncePerDay(address who, uint32 secondsLater) public {
        if (who == address(0)) return;
        require(_checkIn(who, 0), "first");
        uint256 secsLeft = 1 days - (T0 % 1 days); // stay inside the same UTC day
        vm.warp(T0 + (uint256(secondsLater) % secsLeft));
        require(!_checkIn(who, 1), "second check-in the same day must revert");
        (, , , uint32 total, ) = _rec(who);
        require(total == 1, "still one");
    }

    function testFuzz_consecutiveDaysBuildStreak(address who, uint8 n) public {
        if (who == address(0)) return;
        uint256 days_ = uint256(n % 60) + 1;
        for (uint256 i = 0; i < days_; i++) {
            vm.warp(T0 + i * 1 days);
            require(_checkIn(who, uint8(i % 8)), "daily check-in");
        }
        (, uint32 streak, uint32 longest, uint32 total, ) = _rec(who);
        require(streak == days_ && longest == days_ && total == days_, "streak = longest = total = days");
    }

    function testFuzz_missedDayResetsStreak(address who, uint8 gapRaw) public {
        if (who == address(0)) return;
        for (uint256 i = 0; i < 3; i++) {
            vm.warp(T0 + i * 1 days);
            require(_checkIn(who, 2), "build streak of 3");
        }
        uint256 gap = uint256(gapRaw % 30) + 2; // >= 2 days later means at least one day missed
        vm.warp(T0 + (2 + gap) * 1 days);
        require(c.streakOf(who) == 0, "live streak shows 0 after a missed day");
        require(_checkIn(who, 3), "check-in after the gap");
        (, uint32 streak, uint32 longest, uint32 total, ) = _rec(who);
        require(streak == 1 && longest == 3 && total == 4, "reset to 1, longest kept, total counts all");
    }

    function testFuzz_liveStreakSurvivesUntilTheNextDayEnds(address who, uint32 into) public {
        if (who == address(0)) return;
        require(_checkIn(who, 4), "day 0");
        uint256 dayStart = (T0 / 1 days) * 1 days;
        vm.warp(dayStart + 1 days + (uint256(into) % 1 days)); // any time tomorrow
        require(c.streakOf(who) == 1, "streak still live tomorrow");
        vm.warp(dayStart + 2 days + (uint256(into) % 1 days)); // any time the day after
        require(c.streakOf(who) == 0, "gone after a full missed day");
    }

    function testFuzz_walletsAreIndependent(address a, address b) public {
        if (a == address(0) || b == address(0) || a == b) return;
        require(_checkIn(a, 5), "a");
        (, , , uint32 tb, ) = _rec(b);
        require(tb == 0, "b untouched");
        require(_checkIn(b, 6), "b can still check in today");
    }
}
