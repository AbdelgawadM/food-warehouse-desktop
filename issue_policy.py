"""Business rules for planning a unit issue before saving stock movements."""

from dataclasses import dataclass
from decimal import Decimal


@dataclass(frozen=True)
class StockKey:
    warehouse_id: int
    item_id: int


@dataclass(frozen=True)
class IssueLine:
    stock_key: StockKey
    quantity: Decimal


def plan_issue_line(
    *,
    unit_warehouse_id: int,
    item_id: int,
    portion: Decimal,
    beneficiaries: int,
    days: int,
) -> IssueLine:
    """Route the issue to the unit's warehouse and use the item's shared balance."""
    if beneficiaries <= 0 or days <= 0:
        raise ValueError("يجب أن يكون عدد المستفيدين والأيام أكبر من صفر.")
    if not portion.is_finite() or portion <= 0:
        raise ValueError("يجب أن يكون نصيب الفرد كمية موجبة.")

    return IssueLine(
        stock_key=StockKey(unit_warehouse_id, item_id),
        quantity=portion * beneficiaries * days,
    )
