const { app, BrowserWindow } = require("electron");
let window;
app.whenReady().then(() => {
  window = new BrowserWindow({ webPreferences: { sandbox: true } });
  window.loadFile("fixture.html");
});
