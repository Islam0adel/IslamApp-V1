# backend/app/routes/items.py
"""راوتر الأصناف المستقل (/items).

نفس صلاحيات التكويد ونفس إسقاط التكلفة ونفس قفل الحفظ ونفس شكل الرد،
لكن القراءة والكتابة على جدول items وحده. مسارات /coding الخاصة بالأصناف
تفضل شغالة كتوافق مؤقت للأجهزة اللي لسه ما تحدثتش، وهي نفسها تكتب هنا.
"""
import datetime

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.database import get_db
from app.core.items_store import (
    CATALOG_VIEW_CHECKS,
    ITEM_ADD_PERMISSION,
    ITEM_PERMISSION_SECTION,
    delete_item,
    item_price_sections,
    items_changes,
    list_items,
    save_item,
    visible_prices,
)
from app.core.permissions import (
    require_any_section_permission,
    require_section_permission,
)
from app.core.schemas import ItemModel

# راوتر الأصناف
router = APIRouter()


# مسار قائمة الأصناف غير المحذوفة
@router.get("/list/{company_code}")
async def list_items_route(
    company_code: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    # نفس مستهلكي الكتالوج في التكويد: من له صلاحية في قسم مستهلك
    require_any_section_permission(request, CATALOG_VIEW_CHECKS)
    visible = visible_prices(request.state.auth_user)
    sections = item_price_sections(request.state.auth_user)
    try:
        from app.core.price_types import active_price_keys
        return await list_items(db, company_code, visible, sections,
                                await active_price_keys(db, company_code))
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


# مسار حفظ صنف (إضافة أو تعديل)
@router.post("/save")
async def save_item_route(
    data: ItemModel,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    profile = require_section_permission(
        request, ITEM_PERMISSION_SECTION, ITEM_ADD_PERMISSION
    )
    return await save_item(db, data, profile)


# مسار حذف صنف — Soft Delete
@router.delete("/delete/{company_code}/{code}")
async def delete_item_route(
    company_code: str,
    code: str,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    require_section_permission(
        request, ITEM_PERMISSION_SECTION, ITEM_ADD_PERMISSION
    )
    return await delete_item(db, company_code, code)


# مسار التغييرات التزايدية للأصناف
@router.get("/changes/{company_code}")
async def items_changes_route(
    company_code: str,
    request: Request,
    since: str = Query(
        ...,
        description=(
            "وقت آخر مزامنة بصيغة ISO 8601 "
            "مثال: 2026-08-11T14:30:00Z"
        ),
    ),
    db: AsyncSession = Depends(get_db),
):
    require_any_section_permission(request, CATALOG_VIEW_CHECKS)
    visible = visible_prices(request.state.auth_user)
    try:
        since_dt = datetime.datetime.fromisoformat(
            since.replace("Z", "+00:00")
        )
        if since_dt.tzinfo is not None:
            since_dt = since_dt.astimezone(datetime.timezone.utc)
            since_dt = since_dt.replace(tzinfo=None)

        from app.core.price_types import active_price_keys
        return await items_changes(
            db, company_code, since_dt, visible,
            item_price_sections(request.state.auth_user),
            await active_price_keys(db, company_code),
        )

    except ValueError:
        raise HTTPException(
            status_code=400,
            detail="صيغة `since` غير صحيحة، استخدم ISO 8601",
        )

    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))
