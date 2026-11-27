# Словарь синтетических данных маркетплейса

Все таблицы созданы специально для учебного проекта. Идентификаторы не относятся к реальным пользователям, продавцам или заказам.

## Связи таблиц

```text
users 1 ── * sessions 1 ── * events
  │              │              │
  │              └── * orders ──┘
  │                       │
  │                       ├── * order_items * ── 1 listings * ── 1 sellers
  │                       └── * payments
  └── * experiments
```

## users.csv

Одна строка — зарегистрированный пользователь. Первичный ключ: `user_id`.

| Поле | Тип | Описание |
|---|---|---|
| user_id | string | Идентификатор пользователя. |
| registered_at | datetime | Дата и время регистрации. |
| region | string | Регион пользователя; возможен пропуск. |
| acquisition_channel | string | Канал привлечения пользователя. |
| age_group | string | Возрастная группа. |
| is_verified | integer | Флаг верификации: 1 — верифицирован, 0 — нет. |

## sessions.csv

Одна строка — пользовательская или гостевая сессия. Первичный ключ: `session_id`.

| Поле | Тип | Описание |
|---|---|---|
| session_id | string | Идентификатор сессии. |
| user_id | string | Пользователь; пусто для гостевой сессии. |
| session_start | datetime | Начало сессии. |
| session_end | datetime | Зафиксированный конец сессии. |
| platform | string | Платформа: например, android, ios или web. |
| os_name | string | Операционная система. |
| app_version | string | Версия приложения или web-клиента. |
| traffic_source | string | Источник трафика; возможен пропуск. |
| device_type | string | Тип устройства. |
| region | string | Регион сессии. |

## events.csv

Одна строка — продуктовое событие. Первичный ключ: `event_id`.

| Поле | Тип | Описание |
|---|---|---|
| event_id | string | Идентификатор события. |
| session_id | string | Сессия, в которой произошло событие. |
| user_id | string | Пользователь; может отсутствовать у гостя. |
| event_timestamp | datetime | Дата и время события. |
| event_type | string | Тип: session_start, search, listing_view, add_to_cart, checkout_started, order_created, payment_attempt или payment_success. |
| listing_id | string | Товарное объявление, если оно требуется событию. |
| order_id | string | Заказ для событий заказа или оплаты. |
| payment_method | string | Способ оплаты для платёжных событий. |
| error_code | string | Код ошибки; в текущей синтетике поле пустое. |

## sellers.csv

Одна строка — продавец. Первичный ключ: `seller_id`.

| Поле | Тип | Описание |
|---|---|---|
| seller_id | string | Идентификатор продавца. |
| joined_at | datetime | Дата подключения продавца. |
| region | string | Регион продавца. |
| seller_tier | string | Уровень продавца. |
| rating | float | Рейтинг; возможен пропуск. |
| primary_category | string | Основная категория продавца. |
| status | string | Текущий статус продавца. |

## listings.csv

Одна строка — товарное объявление. Первичный ключ: `listing_id`.

| Поле | Тип | Описание |
|---|---|---|
| listing_id | string | Идентификатор объявления. |
| seller_id | string | Продавец объявления. |
| category | string | Категория товара; возможен пропуск. |
| created_at | datetime | Дата создания объявления. |
| base_price | decimal | Базовая цена до скидки. |
| discount_pct | decimal | Скидка в процентах. |
| current_price | decimal | Текущая цена после скидки. |
| stock_qty | integer | Текущий остаток. |
| status | string | Статус объявления. |

## orders.csv

Одна строка — заказ. Первичный ключ: `order_id`.

| Поле | Тип | Описание |
|---|---|---|
| order_id | string | Идентификатор заказа. |
| user_id | string | Покупатель; может отсутствовать у гостя. |
| session_id | string | Сессия оформления. |
| created_at | datetime | Создание заказа. |
| paid_at | datetime | Успешная оплата; пусто до оплаты. |
| shipped_at | datetime | Передача в доставку. |
| delivered_at | datetime | Доставка покупателю. |
| cancelled_at | datetime | Отмена заказа. |
| order_status | string | Текущий статус заказа. |
| items_list_amount | decimal | Сумма товаров до скидок. |
| discount_amount | decimal | Сумма скидки. |
| items_amount | decimal | Стоимость товаров после скидок; используется для Gross GMV. |
| delivery_fee | decimal | Стоимость доставки; не входит в GMV. |
| order_total | decimal | Полная сумма заказа с доставкой. |
| item_count | integer | Число товарных позиций. |

## order_items.csv

Одна строка — товарная позиция заказа. Первичный ключ: `order_item_id`.

| Поле | Тип | Описание |
|---|---|---|
| order_item_id | string | Идентификатор позиции. |
| order_id | string | Заказ. |
| listing_id | string | Товарное объявление. |
| seller_id | string | Продавец позиции. |
| quantity | integer | Количество единиц товара. |
| unit_price | decimal | Фактическая цена единицы. |
| item_discount | decimal | Скидка по позиции. |
| item_amount | decimal | Итоговая сумма позиции. |

## payments.csv

Одна строка — платёжная транзакция или попытка. Первичный ключ: `payment_id`.

| Поле | Тип | Описание |
|---|---|---|
| payment_id | string | Идентификатор транзакции. |
| order_id | string | Заказ. |
| user_id | string | Пользователь; возможен пропуск у гостя. |
| transaction_type | string | Тип операции: charge или refund. |
| payment_attempt | integer | Номер попытки оплаты. |
| payment_timestamp | datetime | Дата и время операции. |
| payment_method | string | Способ оплаты. |
| gateway | string | Платёжный шлюз. |
| payment_status | string | Результат: success или failed. |
| amount | decimal | Сумма операции; возможен пропуск для ошибочной записи. |
| failure_reason | string | Причина отказа; структурно пусто для успешной операции. |

## experiments.csv

Одна строка — назначение пользователя в эксперимент. Первичный ключ: `assignment_id`.

| Поле | Тип | Описание |
|---|---|---|
| assignment_id | string | Идентификатор назначения. |
| experiment_id | string | Название эксперимента. |
| user_id | string | Единица рандомизации. |
| variant | string | Группа control или treatment. |
| assigned_at | datetime | Время назначения в группу. |
| exposure_at | datetime | Время фактического показа; может отсутствовать. |

## Правила анализа

- Полные дубликаты удаляются только в рабочем слое; исходные CSV не изменяются.
- Пропуски не заполняются средним или модой без бизнес-основания.
- Для гостевого заказа применяется технический `buyer_key`, чтобы разные гости не объединялись в одного покупателя.
- Gross GMV использует `orders.items_amount` только для заказов с успешным `charge`.
- Net GMV вычитает успешные `refund` на дату возврата.
- События после `session_end` сохраняются для последовательности воронки, но длительность сессии не рассчитывается.
