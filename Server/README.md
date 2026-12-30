# OpenSign 私有安装服务

适用 Linux、Python 3.11+、systemd。先为自己的域名配置受 iOS 信任的 HTTPS 证书，通过防火墙或 VPN 仅允许授权设备访问。服务没有用户认证，**不要直接向公网开放上传接口**。仅在手机与系统安装进程均能访问的网络上使用。请勿发送 P12、密码或私钥。

在 Server 目录中运行以下命令。先替换示例域名。

```sh
sudo install -d /opt/opensign
sudo install -m644 server.py requirements.txt /opt/opensign/
sudo python3 -m venv /opt/opensign/venv
sudo /opt/opensign/venv/bin/pip install -r /opt/opensign/requirements.txt
printf '%s\n' PUBLIC_ORIGIN=https://ota.example.org ALLOW_UPLOAD=no | sudo tee /etc/opensign.env
sudo install -m644 opensign*.service opensign*.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now opensign.service opensign-clean.timer
```

在已限制访问的 Nginx HTTPS 虚拟主机中配置以下路径。禁用含下载令牌的访问日志，确认上游代理也不缓存或记录敏感链接。

```nginx
location /plist/ {
    access_log off;
    client_max_body_size 2g;
    proxy_request_buffering off;
    proxy_buffering off;
    proxy_http_version 1.1;
    proxy_read_timeout 600s;
    proxy_pass http://127.0.0.1:8088;
}
```

自建客户端可在 App/InstallPolicy.swift 修改 InstallNodes.standard 为自己的 HTTPS 根地址后重新构建。默认仅生成本机回环清单并提供 Safari 跳转页。需要托管 IPA 时，先确认访问范围、磁盘配额及限流策略，再将 /etc/opensign.env 中 ALLOW_UPLOAD 改为 yes 并重启 opensign.service。

单包最大 2 GiB，托管总量默认上限 4 GiB（可用环境变量 IPA_QUOTA_BYTES 调整），超限上传会被拒绝。服务仅检查 ZIP 文件头，不验证签名。下载链接持有者可读取 IPA 及内嵌描述文件。链接 30 分钟后失效，定时器每 5 分钟清理一次，上传时也会清理。避免备份上传目录。用 systemctl list-timers opensign-clean.timer 确认清理任务正常运行。

本地测试运行 python -m unittest。测试使用临时目录和模拟文件，覆盖上传、清单、跳转页、Range 请求和过期回收。
