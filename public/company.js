let state;
const byId = (id) => document.getElementById(id);

function render() {
  byId("focus").value = state.focus;
  byId("notes").value = state.notes;
  byId("metrics").replaceChildren(...state.metrics.map((metric, index) => {
    const item = document.createElement("div");
    item.className = "metric";
    item.innerHTML = `<label></label><input maxlength="80">`;
    item.querySelector("label").textContent = metric.label;
    const input = item.querySelector("input");
    input.value = metric.value;
    input.addEventListener("input", () => { state.metrics[index].value = input.value; });
    return item;
  }));
  byId("tasks").replaceChildren(...state.tasks.map((task, index) => {
    const row = document.createElement("div");
    row.className = "task";
    row.innerHTML = `<select aria-label="Area"><option>product</option><option>growth</option><option>revenue</option></select><input maxlength="180" aria-label="Task"><select aria-label="Status"><option>next</option><option>doing</option><option>done</option></select>`;
    const [area, title, status] = row.children;
    area.value = task.area; title.value = task.title; status.value = task.status;
    area.addEventListener("change", () => { state.tasks[index].area = area.value; });
    title.addEventListener("input", () => { state.tasks[index].title = title.value; });
    status.addEventListener("change", () => { state.tasks[index].status = status.value; });
    return row;
  }));
}

async function save() {
  state.focus = byId("focus").value;
  state.notes = byId("notes").value;
  const response = await fetch("/api/company", { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify(state) });
  if (!response.ok) throw new Error("Company state could not be saved.");
  state = await response.json();
  byId("saved").textContent = "Saved locally";
}

byId("save").addEventListener("click", () => save().catch((error) => { byId("saved").textContent = error.message; }));
byId("add-task").addEventListener("click", () => {
  state.tasks.push({ id: crypto.randomUUID(), title: "New task", area: "product", status: "next" });
  render();
});
byId("operator-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  byId("answer").textContent = "Thinking…";
  const response = await fetch("/api/company/operator", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ question: byId("question").value }) });
  const result = await response.json();
  byId("answer").textContent = response.ok ? result.answer : result.error;
});

const response = await fetch("/api/company");
if (!response.ok) throw new Error("The company dashboard is available only on this Mac.");
state = await response.json();
render();
