// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/**
 * @title Treasury
 * @notice Казна DAO — хранит ETH и ERC20 токены под управлением governance
 * @dev Владелец — TimelockController.
 *      Любой перевод средств из казны требует:
 *      1. Создания предложения в Governor
 *      2. Успешного голосования (кворум + большинство "За")
 *      3. Постановки в очередь TimelockController
 *      4. Ожидания минимальной задержки (защита от атак)
 *      5. Исполнения TimelockController
 *
 *      Это обеспечивает полную децентрализацию управления средствами:
 *      ни один человек не может единолично вывести средства из казны.
 */
contract Treasury is Ownable {
    using SafeERC20 for IERC20;

    // ====================== СОБЫТИЯ ======================

    /**
     * @notice Эмитируется при получении ETH казной
     * @param sender Отправитель ETH
     * @param amount Количество ETH в wei
     */
    event ETHReceived(address indexed sender, uint256 amount);

    /**
     * @notice Эмитируется при переводе ERC20 токенов из казны
     * @param token Адрес токена
     * @param to Получатель
     * @param amount Количество токенов
     */
    event ERC20Transferred(address indexed token, address indexed to, uint256 amount);

    /**
     * @notice Эмитируется при переводе ETH из казны
     * @param to Получатель
     * @param amount Количество ETH в wei
     */
    event ETHTransferred(address indexed to, uint256 amount);

    // ====================== КОНСТРУКТОР ======================

    /**
     * @notice Инициализирует казну с указанным владельцем (TimelockController)
     * @param initialOwner Адрес TimelockController — только он управляет казной
     */
    constructor(address initialOwner) Ownable(initialOwner) {}

    // ====================== ПОЛУЧЕНИЕ СРЕДСТВ ======================

    /**
     * @notice Принимает ETH от любого отправителя
     * @dev receive() вызывается автоматически при прямой отправке ETH на адрес контракта.
     *      Любой может пожертвовать ETH в казну — только governance может вывести.
     */
    receive() external payable {
        emit ETHReceived(msg.sender, msg.value);
    }

    // ====================== ПЕРЕВОДЫ (ТОЛЬКО ЧЕРЕЗ GOVERNANCE) ======================

    /**
     * @notice Переводит ERC20 токены получателю
     * @dev Только TimelockController (владелец) может вызвать эту функцию.
     *      Использует SafeERC20 для поддержки нестандартных токенов (USDT, BNB и др.),
     *      которые могут возвращать false вместо revert при ошибке.
     * @param _token Адрес ERC20 токена для перевода
     * @param to Адрес получателя
     * @param amount Количество токенов для перевода
     */
    function transferERC20(address _token, address to, uint256 amount) external onlyOwner {
        require(_token != address(0), "Treasury: token is zero address");
        require(to != address(0), "Treasury: recipient is zero address");
        require(amount > 0, "Treasury: amount must be positive");

        // SafeERC20 автоматически обрабатывает токены не возвращающие bool
        IERC20(_token).safeTransfer(to, amount);

        emit ERC20Transferred(_token, to, amount);
    }

    /**
     * @notice Переводит ETH получателю
     * @dev Только TimelockController (владелец) может вызвать эту функцию.
     *      Используем call{value: amount}() вместо transfer() потому что:
     *      - transfer() и send() лимитируют газ на 2300, что недостаточно
     *        для контрактов-получателей с логикой в receive()
     *      - call() не имеет такого лимита и является рекомендуемым подходом
     * @param to Адрес получателя ETH
     * @param amount Количество ETH в wei
     */
    function transferETH(address payable to, uint256 amount) external onlyOwner {
        require(to != address(0), "Treasury: recipient is zero address");
        require(amount > 0, "Treasury: amount must be positive");
        require(address(this).balance >= amount, "Treasury: insufficient ETH balance");

        // call возвращает (bool success, bytes data) — проверяем success
        (bool success, ) = to.call{value: amount}("");
        require(success, "Treasury: ETH transfer failed");

        emit ETHTransferred(to, amount);
    }
}
