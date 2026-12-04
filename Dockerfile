# 纯标准库实现，无需 pip 依赖
FROM python:3.12-alpine

LABEL org.opencontainers.image.title="deliver-hub" \
      org.opencontainers.image.description="自托管项目发布管理台：多项目版本线 + 限时签名下载" \
      org.opencontainers.image.licenses="Apache-2.0"

# 非 root 运行
RUN adduser -D -u 10001 hub

WORKDIR /app

COPY app/ /app/

RUN chmod 0444 /app/*.py /app/admin.html && \
    chown -R root:root /app

USER hub

EXPOSE 8992 8991

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD python3 -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8992/api/health',timeout=3).status==200 else 1)"

CMD ["python3", "/app/deliver_admin.py"]
