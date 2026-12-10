import os

import boto3


def handler(event, context):
    # Any message on the topic means "close": the event body is ignored.
    target = os.environ["TARGET_FUNCTION"]
    boto3.client("lambda").put_function_concurrency(
        FunctionName=target, ReservedConcurrentExecutions=0
    )
    print(f"Kill switch fired: {target} throttled to 0 concurrent executions")
    return {"throttled": target}
