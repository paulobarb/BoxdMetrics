import os
import secrets
from fastapi import HTTPException, Header
from slowapi import Limiter
from slowapi.util import get_remote_address

from core.config import API_KEY

is_aws = os.environ.get('LAMBDA_TASK_ROOT')

# --- RATE LIMITER ---
storage_uri = "memory://" if is_aws else os.environ.get("REDIS_URL", "redis://localhost:6379")
limiter = Limiter(key_func=get_remote_address, storage_uri=storage_uri)

# --- API KEY AUTH ---
async def verify_api_key(x_api_key: str | None = Header(None)):
    if not API_KEY:
        raise HTTPException(status_code=503, detail="API key not configured")
    if not x_api_key or not secrets.compare_digest(x_api_key.encode(), API_KEY.encode()):
        raise HTTPException(status_code=401, detail="Invalid API key")
    return True
