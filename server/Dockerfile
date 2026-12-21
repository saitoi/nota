FROM python:3.13-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 NOTA_DATA=/data
WORKDIR /app
COPY requirements.txt ./
RUN python -m pip install --no-cache-dir --disable-pip-version-check -r requirements.txt \
    && mkdir -p /data && chown 10001:10001 /data && chmod 700 /data
COPY nota_server.py ./
USER 10001:10001
ENTRYPOINT ["python","/app/nota_server.py"]
CMD ["serve","--production","--listen","0.0.0.0"]
