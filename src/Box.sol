// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title Box
 * @notice Простое хранилище числового значения под управлением DAO
 * @dev Этот контракт демонстрирует on-chain governance в действии.
 *      Владелец — TimelockController, который исполняет решения Governor.
 *
 *      Полный жизненный цикл governance:
 *      1. PROPOSE: кто-то предлагает Box.store(42) через Governor.propose()
 *      2. VOTE: держатели токенов голосуют в течение votingPeriod блоков
 *      3. QUEUE: после победы предложения оно ставится в очередь TimelockController
 *      4. EXECUTE: через минимальную задержку (minDelay) предложение исполняется
 *      5. RESULT: значение в Box изменено — это доказывает работу governance
 *
 *      Ни один человек не может изменить значение напрямую — только через голосование.
 */
contract Box is Ownable {
    /// @notice Хранимое значение, изменяемое только через governance
    uint256 private value;

    /**
     * @notice Эмитируется при каждом изменении значения
     * @param newValue Новое значение после изменения
     */
    event ValueChanged(uint256 newValue);

    /**
     * @notice Инициализирует Box с указанным владельцем
     * @dev Владелец должен быть TimelockController, а не EOA.
     *      Передача TimelockController как owner обеспечивает:
     *      - только успешные governance предложения могут вызвать store()
     *      - каждое изменение прошло голосование и задержку timelock
     * @param initialOwner Адрес TimelockController (владелец контракта)
     */
    constructor(address initialOwner) Ownable(initialOwner) {}

    /**
     * @notice Сохраняет новое значение
     * @dev Модификатор onlyOwner гарантирует: только TimelockController вызывает эту функцию.
     *      TimelockController исполняет транзакции только после успешного голосования
     *      в Governor и истечения периода задержки (minDelay = 2 дня в продакшене).
     *      Это означает что любое изменение значения:
     *      1. Было предложено участником с достаточным кол-вом токенов
     *      2. Набрало кворум голосов "За"
     *      3. Прошло временную задержку (шанс для вето сообщества)
     * @param newValue Новое значение для хранения
     */
    function store(uint256 newValue) public onlyOwner {
        value = newValue;
        emit ValueChanged(newValue);
    }

    /**
     * @notice Возвращает текущее хранимое значение
     * @return Текущее значение в хранилище
     */
    function retrieve() public view returns (uint256) {
        return value;
    }
}
