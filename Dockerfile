FROM percona/percona-pgbouncer:1.26.2-6

# Add custom entrypoint script
COPY --chown=pgbouncer:pgbouncer entrypoint-wrapper.sh /entrypoint-wrapper.sh
RUN chmod +x /entrypoint-wrapper.sh

# Add the configuration steps, run in name order by the entrypoint
COPY --chown=pgbouncer:pgbouncer entrypoint.d/ /entrypoint.d/
RUN chmod +x /entrypoint.d/*.sh

ENTRYPOINT ["/entrypoint-wrapper.sh"]
CMD ["/usr/bin/pgbouncer", "/etc/pgbouncer/pgbouncer.ini"]
