// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Dojo Check-In
/// @notice One check-in per wallet per UTC day, recorded on-chain. Keeps each wallet's current streak, longest
/// streak and total, and emits the virtue the holder trained that day. No owner, no fees, no funds, no
/// constructor arguments: the bytecode is identical on every chain, so one CREATE2 salt gives the same
/// address everywhere. Anyone may check in; the Dojo Pass trait service only counts holders of a pass.
contract DojoCheckIn {
    /// @notice The eight Bushido virtues, by index: Gi, Yu, Jin, Rei, Makoto, Meiyo, Chugi, Jisei.
    uint8 public constant VIRTUE_COUNT = 8;

    /// @dev Packed into one storage slot. Days are UTC days since the Unix epoch (timestamp / 1 days).
    struct Record {
        uint32 lastDay;
        uint32 streak;
        uint32 longest;
        uint32 total;
    }

    mapping(address => Record) private _records;

    event CheckedIn(address indexed practitioner, uint32 indexed day, uint8 virtue, uint32 streak, uint32 total);

    error AlreadyCheckedInToday(uint32 day);
    error UnknownVirtue(uint8 virtue);

    /// @notice Check in for today, naming the virtue you focused on (0-7).
    function checkIn(uint8 virtue) external {
        if (virtue >= VIRTUE_COUNT) revert UnknownVirtue(virtue);
        uint32 day = today();
        Record memory r = _records[msg.sender];
        if (r.total != 0 && r.lastDay == day) revert AlreadyCheckedInToday(day);

        uint32 streak = (r.total != 0 && r.lastDay + 1 == day) ? r.streak + 1 : 1;
        r.lastDay = day;
        r.streak = streak;
        r.total += 1;
        if (streak > r.longest) r.longest = streak;
        _records[msg.sender] = r;

        emit CheckedIn(msg.sender, day, virtue, streak, r.total);
    }

    /// @notice Current UTC day number.
    function today() public view returns (uint32) {
        return uint32(block.timestamp / 1 days);
    }

    /// @notice The live streak: kept through today and yesterday, 0 once a full day has been missed.
    function streakOf(address practitioner) public view returns (uint32) {
        Record memory r = _records[practitioner];
        if (r.total == 0) return 0;
        uint32 d = today();
        return (r.lastDay == d || r.lastDay + 1 == d) ? r.streak : 0;
    }

    /// @notice Everything recorded for a wallet. `streak` here is the live streak (see streakOf).
    function recordOf(address practitioner)
        external
        view
        returns (uint32 lastDay, uint32 streak, uint32 longest, uint32 total, bool checkedInToday)
    {
        Record memory r = _records[practitioner];
        return (r.lastDay, streakOf(practitioner), r.longest, r.total, r.total != 0 && r.lastDay == today());
    }
}
