FROM docker.io/python:3.12-slim

# 用阿里云 PyPI 镜像：内网直连 pypi.org 有时会在下载大 wheel 时断流
ARG PIP_INDEX=https://mirrors.aliyun.com/pypi/simple/

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

# 先装依赖再拷代码，改业务代码时不必重装依赖
COPY requirements.txt .
RUN pip install --no-cache-dir -i ${PIP_INDEX} -r requirements.txt

COPY app.py .

# 非 root 运行
RUN addgroup --system app && adduser --system --ingroup app app && \
    chown -R app:app /app
USER app

EXPOSE 8080

# --workers 1：单副本演示，多 worker 会让进程内幂等表失效
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8080", "--workers", "1"]