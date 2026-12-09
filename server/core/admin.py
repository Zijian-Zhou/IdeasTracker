from datetime import timedelta

from django import forms
from django.contrib import admin, messages
from django.db.models import Count, Q
from django.shortcuts import redirect, render
from django.urls import path, reverse
from django.utils import timezone
from django.utils.html import format_html

from .admin_site import human_size
from .api_auth import delete_account_data
from .models import Account, InviteCode, RefreshToken, SiteConfig


# ------------------------------------------------------------------ accounts


class DeviceInline(admin.TabularInline):
    model = RefreshToken
    verbose_name = "已登录设备"
    verbose_name_plural = "已登录设备（未过期的登录会话）"
    fields = ("device_name", "created_at", "expires_at")
    readonly_fields = fields
    extra = 0
    can_delete = False

    def get_queryset(self, request):
        return super().get_queryset(request).filter(revoked=False, expires_at__gt=timezone.now())

    def has_add_permission(self, request, obj=None):
        return False


@admin.register(Account)
class AccountAdmin(admin.ModelAdmin):
    list_display = ("username", "is_active", "created_at", "last_seen_at", "records", "storage", "devices")
    list_filter = ("is_active",)
    search_fields = ("username",)
    actions = ("disable", "enable", "sign_out")
    fields = (
        "username",
        "is_active",
        "created_at",
        "last_seen_at",
        "version",
        "storage",
        "recovery_key_updated_at",
        "invite",
        "note",
    )
    readonly_fields = (
        "username",
        "created_at",
        "last_seen_at",
        "version",
        "storage",
        "recovery_key_updated_at",
        "invite",
        "note",
    )
    inlines = (DeviceInline,)

    def get_queryset(self, request):
        now = timezone.now()
        return (
            super()
            .get_queryset(request)
            .annotate(
                n_records=Count("fieldvalue", filter=Q(fieldvalue__field="created_at"), distinct=True),
                n_devices=Count(
                    "tokens", filter=Q(tokens__revoked=False, tokens__expires_at__gt=now), distinct=True
                ),
            )
        )

    def has_add_permission(self, request):
        return False  # accounts are created by the apps (end-to-end encrypted)

    @admin.display(description="记录数", ordering="n_records")
    def records(self, obj):
        return obj.n_records

    @admin.display(description="附件占用", ordering="storage_bytes")
    def storage(self, obj):
        return human_size(obj.storage_bytes)

    @admin.display(description="在线设备", ordering="n_devices")
    def devices(self, obj):
        return obj.n_devices

    @admin.display(description="注册码")
    def invite(self, obj):
        code = InviteCode.objects.filter(used_by=obj).first()
        return code.code if code else "—"

    @admin.display(description="说明")
    def note(self, obj):
        return (
            "数据端到端加密，服务器无法查看内容，也无法替用户重置密码。"
            "用户忘记密码时只能用恢复密钥自助找回。删除用户会同时删除其全部数据和附件。"
        )

    @admin.action(description="停用所选用户（禁止登录和同步）")
    def disable(self, request, queryset):
        n = queryset.update(is_active=False)
        RefreshToken.objects.filter(account__in=queryset).update(revoked=True)
        self.message_user(request, f"已停用 {n} 个用户。")

    @admin.action(description="启用所选用户")
    def enable(self, request, queryset):
        n = queryset.update(is_active=True)
        self.message_user(request, f"已启用 {n} 个用户。")

    @admin.action(description="让所选用户的所有设备重新登录")
    def sign_out(self, request, queryset):
        n = RefreshToken.objects.filter(account__in=queryset, revoked=False).update(revoked=True)
        self.message_user(request, f"已注销 {n} 个登录会话（最多 15 分钟后生效）。")

    def delete_model(self, request, obj):
        delete_account_data(obj)

    def delete_queryset(self, request, queryset):
        for obj in list(queryset):
            delete_account_data(obj)


# ------------------------------------------------------------------ invite codes


class GenerateForm(forms.Form):
    count = forms.IntegerField(label="数量", min_value=1, max_value=200, initial=1)
    note = forms.CharField(label="备注", max_length=200, required=False, help_text="例如发给谁。")
    valid_days = forms.IntegerField(
        label="有效天数", min_value=1, max_value=3650, required=False, help_text="留空表示永不过期。"
    )


class StatusFilter(admin.SimpleListFilter):
    title = "状态"
    parameter_name = "status"

    def lookups(self, request, model_admin):
        return (("unused", "未使用"), ("used", "已使用"), ("expired", "已过期"))

    def queryset(self, request, queryset):
        now = timezone.now()
        if self.value() == "unused":
            return queryset.filter(used_at__isnull=True).filter(Q(expires_at__isnull=True) | Q(expires_at__gt=now))
        if self.value() == "used":
            return queryset.filter(used_at__isnull=False)
        if self.value() == "expired":
            return queryset.filter(used_at__isnull=True, expires_at__lte=now)
        return queryset


@admin.register(InviteCode)
class InviteCodeAdmin(admin.ModelAdmin):
    list_display = ("code_display", "status", "note", "created_at", "expires_at", "used_username", "used_at")
    list_filter = (StatusFilter,)
    search_fields = ("code", "note", "used_username")
    fields = ("code", "note", "expires_at", "created_by", "created_at", "used_username", "used_at")
    readonly_fields = ("code", "created_by", "created_at", "used_username", "used_at")
    change_list_template = "core/invite_changelist.html"

    @admin.display(description="注册码", ordering="code")
    def code_display(self, obj):
        return format_html('<code style="font-size:14px">{}</code>', obj.code)

    @admin.display(description="状态")
    def status(self, obj):
        if obj.used_at:
            return format_html('<span style="color:#888">{}</span>', "已使用")
        if obj.expires_at and obj.expires_at <= timezone.now():
            return format_html('<span style="color:#c00">{}</span>', "已过期")
        return format_html('<span style="color:#186a2c;font-weight:600">{}</span>', "未使用")

    def save_model(self, request, obj, form, change):
        if not change:
            obj.created_by = request.user
        super().save_model(request, obj, form, change)

    def get_urls(self):
        return [
            path("generate/", self.admin_site.admin_view(self.generate_view), name="core_invitecode_generate"),
            *super().get_urls(),
        ]

    def generate_view(self, request):
        if not self.has_add_permission(request):
            return redirect("admin:index")
        codes = None
        if request.method == "POST":
            form = GenerateForm(request.POST)
            if form.is_valid():
                days = form.cleaned_data["valid_days"]
                expires = timezone.now() + timedelta(days=days) if days else None
                codes = [
                    InviteCode.objects.create(
                        note=form.cleaned_data["note"], expires_at=expires, created_by=request.user
                    )
                    for _ in range(form.cleaned_data["count"])
                ]
                messages.success(request, f"已生成 {len(codes)} 个注册码。每个注册码只能注册一次。")
        else:
            form = GenerateForm()
        return render(
            request,
            "core/invite_generate.html",
            {
                **self.admin_site.each_context(request),
                "title": "批量生成注册码",
                "form": form,
                "codes": codes,
                "opts": self.model._meta,
                "changelist_url": reverse("admin:core_invitecode_changelist"),
            },
        )


# ------------------------------------------------------------------ site config


@admin.register(SiteConfig)
class SiteConfigAdmin(admin.ModelAdmin):
    fields = ("web_enabled", "registration_enabled")

    def has_add_permission(self, request):
        return False

    def has_delete_permission(self, request, obj=None):
        return False

    def changelist_view(self, request, extra_context=None):
        obj = SiteConfig.get()
        return redirect(reverse("admin:core_siteconfig_change", args=[obj.pk]))

    def response_change(self, request, obj):
        self.message_user(request, "站点设置已保存。")
        return redirect("admin:index")
