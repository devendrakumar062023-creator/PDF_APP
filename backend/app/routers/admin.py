from fastapi import APIRouter

router = APIRouter()


@router.get("/stats")
def get_admin_stats():
    """Overview metrics for the Next.js Admin Panel."""
    return {
        "total_users": 1240,
        "pro_subscribers": 185,
        "ai_credits_used_today": 3420,
        "storage_used_gb": 48.6,
    }


@router.get("/users")
def list_users():
    """List users & subscription tiers."""
    return [
        {"id": "usr_1", "email": "alice@example.com", "plan": "Pro", "credits_left": 85},
        {"id": "usr_2", "email": "bob@example.com", "plan": "Free", "credits_left": 3},
        {"id": "usr_3", "email": "team@acme.io", "plan": "Business", "credits_left": 950},
    ]
