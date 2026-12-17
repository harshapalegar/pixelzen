//! Keep this client and its numbered elements on the calling MTA thread.
use crate::input::Target;
use anyhow::{Context, Result, bail, ensure};
use std::{
    marker::PhantomData,
    rc::Rc,
    time::{Duration, Instant},
};
use windows::{
    Win32::{
        Foundation::*,
        System::Com::*,
        UI::{
            Accessibility::*,
            Input::KeyboardAndMouse::{VK_A, VK_CONTROL},
            WindowsAndMessaging::IsWindow,
        },
    },
    core::BSTR,
};

const MAX_DEPTH: usize = 60;
const MAX_ITEMS: usize = 1000;
const BUDGET: Duration = Duration::from_millis(1500);

pub struct Client {
    api: IUIAutomation2,
    _thread: PhantomData<Rc<()>>,
}

pub struct Item {
    pub number: usize,
    pub kind: String,
    pub label: String,
    pub enabled: bool,
    pub rect: RECT,
    pub password: bool,
    pub native: HWND,
    pub value: Option<String>,
    root: HWND,
    element: IUIAutomationElement,
    _thread: PhantomData<Rc<()>>,
}

impl Client {
    pub fn new() -> Result<Self> {
        // SAFETY: The caller has initialized COM. The client is apartment-local.
        unsafe {
            let api: IUIAutomation2 =
                CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
            api.SetConnectionTimeout(500)?;
            api.SetTransactionTimeout(1000)?;
            Ok(Self {
                api,
                _thread: PhantomData,
            })
        }
    }

    pub fn list(&self, root: HWND) -> Result<Vec<Item>> {
        self.scan(root, true)
    }
    pub fn structure(&self, root: HWND) -> Result<Vec<Item>> {
        self.scan(root, false)
    }
    fn scan(&self, root: HWND, values: bool) -> Result<Vec<Item>> {
        let start = Instant::now();
        // SAFETY: All references belong to this apartment. The cache deliberately
        // omits Value and Text so a password is never requested in the batch.
        unsafe {
            let cache = self.api.CreateCacheRequest()?;
            cache.SetTreeScope(TreeScope_Subtree)?;
            cache.SetTreeFilter(&self.api.ControlViewCondition()?)?;
            for id in [
                UIA_ControlTypePropertyId,
                UIA_LocalizedControlTypePropertyId,
                UIA_NamePropertyId,
                UIA_IsPasswordPropertyId,
                UIA_IsEnabledPropertyId,
                UIA_BoundingRectanglePropertyId,
                UIA_NativeWindowHandlePropertyId,
            ] {
                cache.AddProperty(id)?;
            }
            let parent = self.api.ElementFromHandleBuildCache(root, &cache)?;
            let mut stack = vec![(parent, 0)];
            let mut items = Vec::new();
            while let Some((el, depth)) = stack.pop() {
                ensure!(start.elapsed() < BUDGET, "UIA time budget exhausted");
                ensure!(depth <= MAX_DEPTH, "UIA tree too deep");
                let password = el.CachedIsPassword()?.as_bool();
                let kind = el.CachedLocalizedControlType()?.to_string();
                let label = if password {
                    String::new()
                } else {
                    el.CachedName()?.to_string()
                };
                let value = if values
                    && !password
                    && el.CachedControlType()? == UIA_EditControlTypeId
                    && !el.CurrentIsPassword()?.as_bool()
                {
                    el.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
                        .and_then(|p| p.CurrentValue())
                        .ok()
                        .map(|s| s.to_string())
                } else {
                    None
                };
                match el.GetCachedChildren() {
                    Ok(children) => {
                        let count = children.Length()?;
                        ensure!(
                            items.len() + stack.len() + 1 + count as usize <= MAX_ITEMS,
                            "too many UIA elements"
                        );
                        for i in (0..count).rev() {
                            stack.push((children.GetElement(i)?, depth + 1));
                        }
                    }
                    // UIA returns a null array for a leaf.
                    Err(e) if e.code() == S_OK => {}
                    Err(e) => return Err(e.into()),
                }
                items.push(Item {
                    number: items.len() + 1,
                    kind,
                    label,
                    enabled: el.CachedIsEnabled()?.as_bool(),
                    rect: el.CachedBoundingRectangle()?,
                    native: el.CachedNativeWindowHandle()?,
                    value,
                    password,
                    root,
                    element: el,
                    _thread: PhantomData,
                });
            }
            ensure!(start.elapsed() < BUDGET, "UIA time budget exhausted");
            Ok(items)
        }
    }
}

impl Item {
    pub fn readable_text_pattern(&self) -> Result<bool> {
        // SAFETY: Only query pattern availability on a public control.
        unsafe {
            Ok(!self.password
                && !self.element.CurrentIsPassword()?.as_bool()
                && self
                    .element
                    .GetCurrentPatternAs::<IUIAutomationTextPattern>(UIA_TextPatternId)
                    .is_ok())
        }
    }
    /// Which text-related patterns the control offers, by name only: no values are read.
    pub fn text_patterns(&self) -> Vec<&'static str> {
        let mut found = Vec::new();
        for (id, name) in [
            (UIA_TextPatternId, "Text"),
            (UIA_TextPattern2Id, "Text2"),
            (UIA_TextEditPatternId, "TextEdit"),
            (UIA_ValuePatternId, "Value"),
            (UIA_LegacyIAccessiblePatternId, "LegacyIAccessible"),
        ] {
            // SAFETY: Only asks whether the pattern exists; the returned object is dropped unread.
            if unsafe { self.element.GetCurrentPattern(id) }.is_ok() {
                found.push(name);
            }
        }
        found
    }
    fn live(&self, target: &Target) -> Result<()> {
        ensure!(target.window() == self.root, "different target");
        target.check()?;
        // SAFETY: UIA owns the interface. IsWindow checks the cached native
        // handle without dereferencing it. Live provider failure means stale.
        unsafe {
            ensure!(
                self.native.is_invalid() || IsWindow(Some(self.native)).as_bool(),
                "stale control"
            );
            ensure!(
                self.element
                    .CurrentIsEnabled()
                    .context("stale control")?
                    .as_bool(),
                "disabled control"
            );
            ensure!(
                self.element
                    .CurrentBoundingRectangle()
                    .context("stale control")?
                    == self.rect,
                "stale geometry"
            );
        }
        target.check()
    }

    fn public(&self, target: &Target) -> Result<()> {
        self.live(target)?;
        // SAFETY: Recheck before reading or typing, even for a previously public field.
        let password = unsafe { self.element.CurrentIsPassword()? }.as_bool();
        ensure!(!self.password && !password, "password field");
        Ok(())
    }

    pub fn read(&self, target: &Target) -> Result<String> {
        self.public(target)?;
        // SAFETY: Query the matching pattern IID on the same apartment.
        unsafe {
            let p: IUIAutomationTextPattern =
                self.element.GetCurrentPatternAs(UIA_TextPatternId)?;
            self.public(target)?;
            Ok(p.DocumentRange()?.GetText(8192)?.to_string())
        }
    }

    pub fn set(&self, target: &Target, value: &str) -> Result<&'static str> {
        self.public(target)?;
        // SAFETY: The BSTR is owned for the synchronous call. Recheck focus
        // after SetFocus before replacing any selected text.
        unsafe {
            if let Ok(p) = self
                .element
                .GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
            {
                self.public(target)?;
                {
                    let _zen = target.acting();
                    p.SetValue(&BSTR::from(value))?;
                }
                return Ok("Value");
            }
            self.public(target)?;
            {
                let _zen = target.acting();
                self.element.SetFocus()?;
            }
            self.public(target)?;
            ensure!(
                self.element.CurrentHasKeyboardFocus()?.as_bool(),
                "focus refused"
            );
            target.chord(&[VK_CONTROL, VK_A])?;
            ensure!(
                self.element.CurrentHasKeyboardFocus()?.as_bool(),
                "focus changed"
            );
            target.text(value)?;
            Ok("focus and type")
        }
    }

    pub fn press(&self, target: &Target) -> Result<&'static str> {
        self.live(target)?;
        // SAFETY: Each typed interface corresponds to the requested pattern.
        // Fall through only when absent. Retrying a timed-out action risks
        // executing it twice.
        unsafe {
            let el = &self.element;
            if let Ok(p) = el.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)
            {
                self.live(target)?;
                {
                    let _zen = target.acting();
                    p.Invoke()?;
                }
                return Ok("Invoke");
            }
            if let Ok(p) = el.GetCurrentPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId)
            {
                self.live(target)?;
                {
                    let _zen = target.acting();
                    p.Toggle()?;
                }
                return Ok("Toggle");
            }
            if let Ok(p) = el.GetCurrentPatternAs::<IUIAutomationSelectionItemPattern>(
                UIA_SelectionItemPatternId,
            ) {
                self.live(target)?;
                {
                    let _zen = target.acting();
                    p.Select()?;
                }
                return Ok("SelectionItem");
            }
            if let Ok(p) = el.GetCurrentPatternAs::<IUIAutomationExpandCollapsePattern>(
                UIA_ExpandCollapsePatternId,
            ) {
                let state = p.CurrentExpandCollapseState()?;
                self.live(target)?;
                if state == ExpandCollapseState_Expanded {
                    {
                        let _zen = target.acting();
                        p.Collapse()?;
                    }
                } else {
                    {
                        let _zen = target.acting();
                        p.Expand()?;
                    }
                }
                return Ok("ExpandCollapse");
            }
            if let Ok(p) = el.GetCurrentPatternAs::<IUIAutomationLegacyIAccessiblePattern>(
                UIA_LegacyIAccessiblePatternId,
            ) && !p.CurrentDefaultAction()?.is_empty()
            {
                self.live(target)?;
                {
                    let _zen = target.acting();
                    p.DoDefaultAction()?;
                }
                return Ok("LegacyIAccessible");
            }
            self.live(target)?;
            let r = self.rect;
            if r.right <= r.left || r.bottom <= r.top {
                bail!("no click point");
            }
            let point = POINT {
                x: r.left.midpoint(r.right),
                y: r.top.midpoint(r.bottom),
            };
            let api: IUIAutomation = CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
            ensure!(
                api.CompareElements(el, &api.ElementFromPoint(point)?)?
                    .as_bool(),
                "covered control"
            );
            target.click(point)?;
            Ok("click")
        }
    }
}
